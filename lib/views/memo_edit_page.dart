import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;

import '../core/app_config.dart';
import '../core/app_log.dart';
import '../models/memo.dart';
import '../providers.dart';
import '../theme.dart';
import '../widgets/attachment_mosaic.dart';
import 'attachment_viewer_page.dart';

/// 编辑一条**文本**笔记：图片 + 正文 + 标签。
///
/// 语音笔记不进来——正文是 Whisper 的转写结果，改它等于伪造转写，
/// 而且音频本身也没法编辑。详情页只在 `kind == text` 时给入口。
///
/// 保存不是"只改本地"：正文写回 `outbox/<id>.txt`、标签写进
/// `outbox/<id>.meta.json`，Syncthing 送到 Mac 后自动重跑一次提炼。
///
/// 图片是例外：它落在 `outbox/<id>.attachments/`，**选了就立刻写盘**，
/// 不参与"保存"这一步。理由见 [AttachmentService]——图片不送去提炼，
/// 也不该因为用户放弃改正文而白丢。
class MemoEditPage extends ConsumerStatefulWidget {
  const MemoEditPage({super.key, required this.memo});

  final Memo memo;

  @override
  ConsumerState<MemoEditPage> createState() => _MemoEditPageState();
}

class _MemoEditPageState extends ConsumerState<MemoEditPage> {
  late final TextEditingController _body;
  late final TextEditingController _tagInput;
  late List<String> _tags;
  bool _tagsEdited = false;
  bool _saving = false;

  List<File> _images = const <File>[];
  bool _imagesLoading = true;
  bool _imageBusy = false;

  @override
  void initState() {
    super.initState();
    _body = TextEditingController(text: widget.memo.rawText);
    _tagInput = TextEditingController();
    _tags = List<String>.from(widget.memo.tags);
    _body.addListener(_onChanged);
    unawaited(_loadImages());
  }

  @override
  void dispose() {
    _body.removeListener(_onChanged);
    _body.dispose();
    _tagInput.dispose();
    super.dispose();
  }

  void _onChanged() => setState(() {});

  // ------------------------------------------------------------- 图片附件

  Future<void> _loadImages() async {
    final files = await ref
        .read(servicesProvider)
        .attachments
        .list(widget.memo.authorDir, widget.memo.id);
    if (!mounted) return;
    setState(() {
      _images = files;
      _imagesLoading = false;
    });
  }

  /// 选图：相册可多选，相机单张。
  ///
  /// 每张图都是**选完立刻落盘**，不挂在"保存"按钮上：图片不参与提炼，
  /// 用户放弃改正文时也不该把刚拍的图一起丢掉。
  Future<void> _pickImages() async {
    if (_imageBusy) return;
    final remaining = AppConfig.maxImagesPerNote - _images.length;
    if (remaining <= 0) {
      _toast('一条笔记最多 ${AppConfig.maxImagesPerNote} 张图片');
      return;
    }
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: AppSpace.sm),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, size: 20),
              title: Text('从相册选择', style: AppType.body),
              onTap: () => Navigator.of(context).pop(ImageSource.gallery),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined, size: 20),
              title: Text('拍照', style: AppType.body),
              onTap: () => Navigator.of(context).pop(ImageSource.camera),
            ),
            const SizedBox(height: AppSpace.sm),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

    setState(() => _imageBusy = true);
    try {
      final picker = ImagePicker();
      final picked = <XFile>[];
      if (source == ImageSource.camera) {
        final shot = await picker.pickImage(source: ImageSource.camera);
        if (shot != null) picked.add(shot);
      } else {
        picked.addAll(await picker.pickMultiImage());
      }
      if (picked.isEmpty) return;

      final attachments = ref.read(servicesProvider).attachments;
      var added = 0;
      for (final item in picked.take(remaining)) {
        try {
          await attachments.add(
            dirName: widget.memo.authorDir,
            memoId: widget.memo.id,
            source: File(item.path),
          );
          added += 1;
        } on Object catch (error) {
          AppLog.w('edit', '添加图片失败（${item.name}）：$error');
        }
      }
      await _loadImages();
      if (!mounted) return;
      if (added > 0) {
        _toast('已添加 $added 张图片');
      } else {
        _toast('图片添加失败，请重试');
      }
    } on Object catch (error) {
      AppLog.w('edit', '打开相册/相机失败：$error');
      _toast('打不开相册或相机：$error');
    } finally {
      if (mounted) setState(() => _imageBusy = false);
    }
  }

  /// 删除一张图，并给一次「撤销」——同步目录里没有回收站，
  /// 误删就是永久丢，必须留一条退路。
  Future<void> _removeImage(File file) async {
    final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on Object catch (error) {
      _toast('读不到这张图片：$error');
      return;
    }
    final name = p.basename(file.path);
    try {
      await ref.read(servicesProvider).attachments.remove(file);
    } on Object catch (error) {
      _toast('删除失败：$error');
      return;
    }
    await _loadImages();
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('已删除图片'),
          duration: const Duration(seconds: 5),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () => unawaited(_restoreImage(name, bytes)),
          ),
        ),
      );
  }

  Future<void> _restoreImage(String name, Uint8List bytes) async {
    try {
      await ref
          .read(servicesProvider)
          .attachments
          .writeBytes(
            target: File(
              p.join(
                ref
                    .read(servicesProvider)
                    .attachments
                    .dirFor(widget.memo.authorDir, widget.memo.id)
                    .path,
                name,
              ),
            ),
            bytes: bytes,
          );
      await _loadImages();
    } on Object catch (error) {
      _toast('撤销失败：$error');
    }
  }

  void _openViewer(int index) {
    if (_images.isEmpty) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            AttachmentViewerPage(files: _images, initialIndex: index),
      ),
    );
  }

  bool get _dirty {
    if (_body.text.trim() != widget.memo.rawText.trim()) return true;
    if (!_tagsEdited) return false;
    return true;
  }

  bool get _canSave => !_saving && _body.text.trim().isNotEmpty;

  void _addTag(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return;
    if (text.length > AppConfig.maxTagLength) {
      _toast('标签太长（最多 ${AppConfig.maxTagLength} 个字）');
      return;
    }
    final exists = _tags.any((tag) => tag.toLowerCase() == text.toLowerCase());
    if (exists) {
      _tagInput.clear();
      return;
    }
    if (_tags.length >= AppConfig.maxUserTags) {
      _toast('最多 ${AppConfig.maxUserTags} 个标签');
      return;
    }
    setState(() {
      _tags.add(text);
      _tagsEdited = true;
      _tagInput.clear();
    });
  }

  void _removeTag(String tag) {
    setState(() {
      _tags.remove(tag);
      _tagsEdited = true;
    });
  }

  Future<void> _save() async {
    if (!_canSave) return;
    setState(() => _saving = true);
    final updated = await ref
        .read(memoListProvider.notifier)
        .saveEdit(
          memo: widget.memo,
          content: _body.text,
          tags: _tags,
          tagsEdited: _tagsEdited,
        );
    if (!mounted) return;
    setState(() => _saving = false);
    if (updated == null) {
      _toast('保存失败，请重试（设置 → 诊断 可看原因）');
      return;
    }
    Navigator.of(context).pop(updated);
  }

  Future<bool> _confirmDiscard() async {
    if (!_dirty || _saving) return true;
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃这次修改？'),
        content: const Text('改动还没有保存，返回后会丢失。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('继续编辑'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('放弃', style: TextStyle(color: AppTheme.danger)),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final suggestions = ref.watch(tagCountsProvider);
    return PopScope(
      canPop: !_dirty || _saving,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        // 先把 Navigator 抓在手里：await 之后 build 的 context 可能已经失效，
        // 分析器也不会认 `mounted` 能护住它。
        final navigator = Navigator.of(context);
        if (await _confirmDiscard() && mounted) {
          navigator.pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('编辑文本'),
          actions: [
            TextButton(
              onPressed: _canSave ? _save : null,
              child: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('保存'),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.pageInset,
            AppSpace.md,
            AppSpace.pageInset,
            40,
          ),
          children: [
            Row(
              children: [
                const Expanded(child: _SectionLabel('图片')),
                Text(
                  '${_images.length}/${AppConfig.maxImagesPerNote}',
                  style: AppTheme.mono,
                ),
              ],
            ),
            const SizedBox(height: AppSpace.sm),
            if (_imagesLoading)
              const SizedBox(
                height: 64,
                child: Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            else ...[
              if (_images.isNotEmpty) ...[
                AttachmentMosaic(
                  files: _images,
                  onTap: _openViewer,
                  onRemove: (file) => unawaited(_removeImage(file)),
                ),
                const SizedBox(height: AppSpace.sm + 2),
              ],
              _AddImageButton(
                busy: _imageBusy,
                onTap: _images.length >= AppConfig.maxImagesPerNote
                    ? null
                    : () => unawaited(_pickImages()),
              ),
            ],
            const SizedBox(height: AppSpace.xxl),
            _Hint(
              text:
                  '保存后会同步到电脑重新提炼：摘要、知识点、待办都会按新内容重算，标签以你写的为准。'
                  '图片只随笔记存档，不会送去识别，选完就已经存好了。',
            ),
            const SizedBox(height: AppSpace.xxl),
            const _SectionLabel('正文'),
            const SizedBox(height: AppSpace.sm),
            TextField(
              controller: _body,
              minLines: 12,
              maxLines: null,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              style: const TextStyle(fontSize: 14.5, height: 1.85),
              decoration: const InputDecoration(
                hintText: '写下要记的内容…',
                hintStyle: AppType.inputHint,
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: AppSpace.xxl),
            Row(
              children: [
                const Expanded(child: _SectionLabel('标签')),
                Text(
                  '${_tags.length}/${AppConfig.maxUserTags}',
                  style: AppTheme.mono,
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_tags.isEmpty)
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(
                  '还没有标签。加几个，以后按标签找得到。',
                  style: TextStyle(fontSize: 12.5, color: AppTheme.muted),
                ),
              )
            else
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final tag in _tags)
                    InputChip(
                      label: Text(tag),
                      labelStyle: const TextStyle(
                        fontSize: 12.5,
                        color: AppTheme.primary,
                        fontWeight: FontWeight.w500,
                      ),
                      backgroundColor: AppTheme.surfaceSoft,
                      side: BorderSide.none,
                      deleteIconColor: AppTheme.primaryMid,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(
                          AppSpace.radiusChip,
                        ),
                      ),
                      onDeleted: () => _removeTag(tag),
                    ),
                ],
              ),
            const SizedBox(height: AppSpace.md),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _tagInput,
                    textInputAction: TextInputAction.done,
                    onSubmitted: _addTag,
                    style: const TextStyle(fontSize: 13.5),
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: '添加标签，回车确认',
                    ),
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                IconButton(
                  onPressed: () => _addTag(_tagInput.text),
                  icon: const Icon(Icons.add, size: 18),
                  color: AppTheme.primary,
                ),
              ],
            ),
            // 已有标签：点一下就加，避免用户自己造同义变体。
            suggestions.when(
              data: (items) {
                final pool = items
                    .map((e) => e.tag)
                    .where(
                      (tag) => !_tags.any(
                        (picked) => picked.toLowerCase() == tag.toLowerCase(),
                      ),
                    )
                    .take(12)
                    .toList(growable: false);
                if (pool.isEmpty) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(top: AppSpace.xxl),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('已有标签', style: AppType.section),
                      const SizedBox(height: AppSpace.sm),
                      Wrap(
                        spacing: AppSpace.lg,
                        runSpacing: AppSpace.sm,
                        children: [
                          for (final tag in pool)
                            InkWell(
                              onTap: () => _addTag(tag),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 3,
                                ),
                                child: Text(
                                  '+ $tag',
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    color: AppTheme.muted,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              },
              loading: () => const SizedBox.shrink(),
              error: (_, _) => const SizedBox.shrink(),
            ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _canSave ? _save : null,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(46),
                backgroundColor: AppTheme.primary,
              ),
              child: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Text('保存并重新提炼'),
            ),
            const SizedBox(height: 10),
            const Text(
              '语音记录不支持编辑：它的正文是转写结果，改了就不真实了。',
              style: TextStyle(fontSize: 11.5, color: AppTheme.muted),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(text, style: AppType.section);
  }
}

/// 「添加图片」：一条和输入框同宽的面板按钮，不抢正文的注意力。
class _AddImageButton extends StatelessWidget {
  const _AddImageButton({required this.onTap, required this.busy});

  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null && !busy;
    return Material(
      color: AppTheme.surface,
      borderRadius: BorderRadius.circular(AppSpace.radiusField),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppSpace.radiusField),
        onTap: enabled ? onTap : null,
        child: Container(
          height: 46,
          width: double.infinity,
          decoration: AppTheme.panel(radius: AppSpace.radiusField),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (busy)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Icon(
                  Icons.add_photo_alternate_outlined,
                  size: 18,
                  color: enabled ? AppTheme.primary : AppTheme.faint,
                ),
              const SizedBox(width: AppSpace.sm),
              Text(
                busy ? '正在处理图片…' : '添加图片',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                  color: enabled ? AppTheme.primary : AppTheme.faint,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 一条浅淡的说明，用一条青碧细线起头，不铺色块。
class _Hint extends StatelessWidget {
  const _Hint({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 2,
          height: 34,
          decoration: BoxDecoration(
            color: AppTheme.primaryMid,
            borderRadius: BorderRadius.circular(1),
          ),
        ),
        const SizedBox(width: AppSpace.md),
        Expanded(child: Text(text, style: AppType.caption)),
      ],
    );
  }
}
