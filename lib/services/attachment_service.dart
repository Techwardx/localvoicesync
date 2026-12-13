import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../core/app_config.dart';
import '../core/app_log.dart';
import '../core/app_paths.dart';
import 'atomic_io.dart';

/// 笔记图片附件。
///
/// ## 存在哪里
///
/// `<同步根>/<成员>_Notes/outbox/<memoId>.attachments/`——和正文并排，
/// 跟着 Syncthing 一起走。
///
/// 选这个方案而不是"App 私有目录"或"塞进数据库 BLOB"的理由：
///
/// 1. **文件是唯一真源。** 数据库只是缓存，Mac 回传的 JSON 会整体覆盖记录；
///    图片要是只存在 DB 里，重新入库一次就没了。放进目录后，**目录内容就是
///    清单**，不需要任何字段来记住"这条笔记有几张图、叫什么名字"。
/// 2. **换设备/重装不丢。** 私有区卸载即清空；同步目录里 Mac 上永远留一份。
/// 3. **Mac 端零改动。** 它只处理 `.m4a/.txt` 后缀且只认文件，目录整段跳过，
///    图片既不会触发提炼，也不会被当成待处理任务。
/// 4. **不参与检索。** 图片不做 OCR、不进向量，纯粹是"看着方便"。
///
/// ## 命名
///
/// `yyyyMMdd_HHmmss_SSS.jpg`，按文件名排序就是拍摄/添加顺序——这也是
/// 界面上的显示顺序，所以不需要额外的排序字段。
class AttachmentService {
  AttachmentService({required AppPaths paths}) : _paths = paths;

  final AppPaths _paths;

  /// 单条笔记的图片目录。
  Directory dirFor(String dirName, String memoId) => Directory(
    p.join(
      _paths.outboxDir(dirName).path,
      '$memoId${AppConfig.attachmentDirSuffix}',
    ),
  );

  /// 列出某条笔记的图片，按文件名（= 添加时间）升序。
  ///
  /// 读失败一律返回空列表：详情页少显示几张图，比整页崩掉好得多。
  Future<List<File>> list(String dirName, String memoId) async {
    if (dirName.isEmpty || memoId.isEmpty) return const <File>[];
    final dir = dirFor(dirName, memoId);
    try {
      if (!await dir.exists()) return const <File>[];
      final files = <File>[];
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (!isImageName(p.basename(entity.path))) continue;
        files.add(entity);
      }
      files.sort((a, b) => p.basename(a.path).compareTo(p.basename(b.path)));
      return files;
    } on Object catch (error) {
      AppLog.w('attach', '读取图片附件失败（按空处理）：$error');
      return const <File>[];
    }
  }

  /// 把一张外部图片收进笔记目录。
  ///
  /// 先压缩（长边 1600、JPEG 82），再走 `.part → rename` 的原子写入——
  /// 半张图被 Syncthing 传出去的话，对面就是一张坏图。
  ///
  /// 压缩失败（HEIC、超大图解码不动）时**按原始字节保存**：能存下来
  /// 总比"添加失败"强，显示端解不开就画一个占位块。
  Future<File> add({
    required String dirName,
    required String memoId,
    required File source,
  }) async {
    final dir = dirFor(dirName, memoId);
    await dir.create(recursive: true);
    final bytes = await source.readAsBytes();
    final compressed = await compress(bytes);
    final extension = compressed == null
        ? _sourceExtension(source.path)
        : '.jpg';
    final target = await _uniqueTarget(dir, extension);
    await writeBytes(target: target, bytes: compressed ?? bytes);
    AppLog.i(
      'attach',
      '已添加图片 ${p.basename(target.path)}'
          '（${_kb(bytes.length)} → ${_kb((compressed ?? bytes).length)}）',
    );
    return target;
  }

  /// 按原样写回一个文件（撤销删除时用）。
  Future<File> writeBytes({
    required File target,
    required Uint8List bytes,
  }) async {
    final part = File('${target.path}${AtomicIo.partSuffix}');
    await part.parent.create(recursive: true);
    await part.writeAsBytes(bytes, flush: true);
    return AtomicIo.promote(part, target);
  }

  /// 删除一张图。调用方负责先读好字节（用于撤销）。
  Future<void> remove(File file) async {
    try {
      if (await file.exists()) await file.delete();
      AppLog.i('attach', '已删除图片 ${p.basename(file.path)}');
    } on Object catch (error) {
      AppLog.w('attach', '删除图片失败：$error');
      rethrow;
    }
  }

  /// 笔记被删除时顺手清掉图片目录（失败不影响删除本身）。
  Future<void> removeAll(String dirName, String memoId) async {
    final dir = dirFor(dirName, memoId);
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on Object catch (error) {
      AppLog.w('attach', '清理图片目录失败（不影响记录删除）：$error');
    }
  }

  /// 压缩：解码 → 按 EXIF 摆正 → 长边缩到 1600 → JPEG。
  ///
  /// **必须 `bakeOrientation`**：手机照片常常是"像素横躺 + EXIF 标 90°"，
  /// 只解码不摆正的话，存下来的就是一张躺着的图。
  ///
  /// 放到独立 isolate 里跑：一张 4000px 的图在纯 Dart 里解码要几百毫秒到
  /// 一两秒，留在主 isolate 会让"添加图片"这个动作把界面卡住。
  static Future<Uint8List?> compress(Uint8List bytes) async {
    try {
      return await Isolate.run(() => compressSync(bytes));
    } on Object catch (error) {
      AppLog.w('attach', '图片压缩失败，按原图保存：$error');
      return null;
    }
  }

  /// 同步版本的压缩实现（可单测、也可直接在 isolate 里跑）。
  static Uint8List? compressSync(Uint8List bytes) {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    var image = img.bakeOrientation(decoded);
    const maxSide = AppConfig.imageMaxSide;
    if (image.width > maxSide || image.height > maxSide) {
      image = image.width >= image.height
          ? img.copyResize(
              image,
              width: maxSide,
              interpolation: img.Interpolation.average,
            )
          : img.copyResize(
              image,
              height: maxSide,
              interpolation: img.Interpolation.average,
            );
    }
    return Uint8List.fromList(
      img.encodeJpg(image, quality: AppConfig.imageJpegQuality),
    );
  }

  /// 文件名时间戳：`20261213_233455_123`。按名字排序 = 按时间排序。
  static String stamp(DateTime moment) {
    String two(int value) => value.toString().padLeft(2, '0');
    final millis = moment.millisecond.toString().padLeft(3, '0');
    return '${moment.year}${two(moment.month)}${two(moment.day)}'
        '_${two(moment.hour)}${two(moment.minute)}${two(moment.second)}'
        '_$millis';
  }

  static bool isImageName(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith(AtomicIo.partSuffix)) return false;
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp');
  }

  Future<File> _uniqueTarget(Directory dir, String extension) async {
    final base = stamp(DateTime.now());
    var candidate = File(p.join(dir.path, '$base$extension'));
    var counter = 1;
    while (await candidate.exists()) {
      counter += 1;
      candidate = File(p.join(dir.path, '${base}_$counter$extension'));
    }
    return candidate;
  }

  /// 压缩不了时保留原扩展名，至少文件还能被正确识别。
  static String _sourceExtension(String path) {
    final ext = p.extension(path).toLowerCase();
    const allowed = <String>{'.jpg', '.jpeg', '.png', '.webp'};
    return allowed.contains(ext) ? ext : '.jpg';
  }

  static String _kb(int bytes) => '${(bytes / 1024).toStringAsFixed(0)}KB';
}
