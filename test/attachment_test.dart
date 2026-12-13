import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:local_voice_sync/core/app_config.dart';
import 'package:local_voice_sync/services/attachment_service.dart';

/// 图片附件的纯逻辑部分。
///
/// 落盘/删文件那些要真目录，这里只钉住两件最容易出错的事：
/// **文件名排序 = 显示顺序**，以及**压缩后的尺寸上限**。
void main() {
  group('文件名时间戳', () {
    test('按名字排序等于按时间排序', () {
      final first = AttachmentService.stamp(
        DateTime(2026, 12, 13, 23, 34, 55, 100),
      );
      final second = AttachmentService.stamp(
        DateTime(2026, 12, 13, 23, 34, 55, 900),
      );
      final third = AttachmentService.stamp(
        DateTime(2026, 12, 14, 0, 0, 0, 0),
      );
      expect(first.compareTo(second), lessThan(0));
      expect(second.compareTo(third), lessThan(0));
      // 跨天、跨月都要保持字典序（补零的意义就在这）。
      expect(AttachmentService.stamp(DateTime(2026, 1, 9, 8, 5, 1)), '20260109_080501_000');
    });

    test('毫秒补足三位', () {
      expect(
        AttachmentService.stamp(DateTime(2026, 3, 4, 5, 6, 7, 8)),
        endsWith('_008'),
      );
    });
  });

  group('文件识别', () {
    test('只把真正的图片当附件', () {
      expect(AttachmentService.isImageName('20260101_000000_000.jpg'), isTrue);
      expect(AttachmentService.isImageName('x.JPEG'), isTrue);
      expect(AttachmentService.isImageName('x.png'), isTrue);
      expect(AttachmentService.isImageName('x.webp'), isTrue);
      // 半截文件绝不能显示成一张图。
      expect(AttachmentService.isImageName('x.jpg.part'), isFalse);
      expect(AttachmentService.isImageName('memo_20260101.txt'), isFalse);
      expect(AttachmentService.isImageName('memo_20260101.meta.json'), isFalse);
    });
  });

  group('压缩', () {
    test('长边超过上限时等比缩小', () {
      final source = img.Image(width: 3200, height: 1600);
      img.fill(source, color: img.ColorRgb8(200, 210, 205));
      final bytes = Uint8List.fromList(img.encodeJpg(source, quality: 95));

      final compressed = AttachmentService.compressSync(bytes);
      expect(compressed, isNotNull);
      final decoded = img.decodeImage(compressed!)!;
      expect(decoded.width, AppConfig.imageMaxSide);
      expect(decoded.height, AppConfig.imageMaxSide ~/ 2);
    });

    test('小图不放大', () {
      final source = img.Image(width: 640, height: 480);
      img.fill(source, color: img.ColorRgb8(30, 60, 55));
      final bytes = Uint8List.fromList(img.encodeJpg(source, quality: 95));

      final decoded = img.decodeImage(AttachmentService.compressSync(bytes)!)!;
      expect(decoded.width, 640);
      expect(decoded.height, 480);
    });

    test('解不开的字节返回 null（调用方按原图保存）', () {
      expect(
        AttachmentService.compressSync(Uint8List.fromList(<int>[1, 2, 3, 4])),
        isNull,
      );
    });
  });
}
