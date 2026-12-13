import 'dart:io';

import 'package:flutter/material.dart';

import '../theme.dart';

/// 笔记图片的马赛克缩略图。
///
/// 排版目标是「一屏之内看完」，不是把图片一张张往下铺：
///
/// ```
/// 1 张：整宽一张
/// 2 张：左右并排（各正方形）
/// 3 张：左边一张大方图 + 右边两张上下叠   ← 与参考图一致
/// 4 张以上：2×2，第四格盖一层 "+N"
/// ```
///
/// 高度都按可用宽度算，所以不论几张图，这块区域最多占屏幕高度的一小半。
class AttachmentMosaic extends StatelessWidget {
  const AttachmentMosaic({
    super.key,
    required this.files,
    this.onTap,
    this.onRemove,
    this.gap = 6,
  });

  final List<File> files;

  /// 点第 index 张（顺序与 [files] 一致）。
  final ValueChanged<int>? onTap;

  /// 传入则在每张右上角显示一个删除按钮（编辑页用）。
  final ValueChanged<File>? onRemove;

  final double gap;

  @override
  Widget build(BuildContext context) {
    if (files.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        // 两张并排时每格的宽度，也是"正方形格子"的边长。
        final cellW = (width - gap) / 2;

        if (files.length == 1) {
          return _tile(context, index: 0, width: width, height: width * 0.72);
        }
        if (files.length == 2) {
          return Row(
            children: [
              _tile(context, index: 0, width: cellW, height: cellW),
              SizedBox(width: gap),
              _tile(context, index: 1, width: cellW, height: cellW),
            ],
          );
        }
        if (files.length == 3) {
          // 左格占满两行的高度 → 正方形；右侧两格各占一半高。
          final rowH = (cellW - gap) / 2;
          return Row(
            children: [
              _tile(context, index: 0, width: cellW, height: cellW),
              SizedBox(width: gap),
              Column(
                children: [
                  _tile(context, index: 1, width: cellW, height: rowH),
                  SizedBox(height: gap),
                  _tile(context, index: 2, width: cellW, height: rowH),
                ],
              ),
            ],
          );
        }

        // 4 张以上：2×2。整体高度按 0.66 倍宽度收，比两行正方形矮一截，
        // 免得图片区把摘要挤到屏幕外面去。
        final rowH = (width * 0.66 - gap) / 2;
        final extra = files.length - 4;
        return Column(
          children: [
            Row(
              children: [
                _tile(context, index: 0, width: cellW, height: rowH),
                SizedBox(width: gap),
                _tile(context, index: 1, width: cellW, height: rowH),
              ],
            ),
            SizedBox(height: gap),
            Row(
              children: [
                _tile(context, index: 2, width: cellW, height: rowH),
                SizedBox(width: gap),
                _tile(
                  context,
                  index: 3,
                  width: cellW,
                  height: rowH,
                  overlayCount: extra > 0 ? extra : 0,
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _tile(
    BuildContext context, {
    required int index,
    required double width,
    required double height,
    int overlayCount = 0,
  }) {
    final file = files[index];
    // cacheWidth 用物理像素：把 4000px 的原图整张读进内存只为画一个
    // 150pt 的格子，是白烧几十 MB 堆内存。
    final cacheWidth = (width * MediaQuery.devicePixelRatioOf(context)).round();
    return SizedBox(
      width: width,
      height: height,
      child: _MosaicTile(
        file: file,
        cacheWidth: cacheWidth,
        overlayCount: overlayCount,
        onTap: onTap == null ? null : () => onTap!(index),
        onRemove: onRemove == null ? null : () => onRemove!(file),
      ),
    );
  }
}

class _MosaicTile extends StatelessWidget {
  const _MosaicTile({
    required this.file,
    required this.cacheWidth,
    this.onTap,
    this.onRemove,
    this.overlayCount = 0,
  });

  final File file;
  final int cacheWidth;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;
  final int overlayCount;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
            color: AppTheme.surfaceSoft,
            child: Image.file(
              file,
              fit: BoxFit.cover,
              cacheWidth: cacheWidth,
              gaplessPlayback: true,
              errorBuilder: (context, error, stack) => const Center(
                child: Icon(
                  Icons.broken_image_outlined,
                  size: 20,
                  color: AppTheme.faint,
                ),
              ),
            ),
          ),
          if (overlayCount > 0)
            ColoredBox(
              color: const Color(0x66000000),
              child: Center(
                child: Text(
                  '+$overlayCount',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          if (onTap != null)
            Material(
              color: Colors.transparent,
              child: InkWell(onTap: onTap, splashColor: Colors.transparent),
            ),
          if (onRemove != null)
            Positioned(top: 4, right: 4, child: _RemoveBadge(onTap: onRemove!)),
        ],
      ),
    );
  }
}

/// 右上角的删除按钮：半透明黑底 + 白叉，压在图上也不抢眼。
class _RemoveBadge extends StatelessWidget {
  const _RemoveBadge({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0x8A1A1D1B),
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: const SizedBox(
          width: 24,
          height: 24,
          child: Icon(Icons.close, size: 14, color: Colors.white),
        ),
      ),
    );
  }
}
