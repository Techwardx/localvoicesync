import 'dart:io';

import 'package:flutter/material.dart';

/// 全屏看笔记里的图片：左右翻页 + 双指放大。
///
/// 缩略图是 `BoxFit.cover` 裁过的，看清单据上的字必须能点开看原图。
class AttachmentViewerPage extends StatefulWidget {
  const AttachmentViewerPage({
    super.key,
    required this.files,
    this.initialIndex = 0,
  });

  final List<File> files;
  final int initialIndex;

  @override
  State<AttachmentViewerPage> createState() => _AttachmentViewerPageState();
}

class _AttachmentViewerPageState extends State<AttachmentViewerPage> {
  late final PageController _controller = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.files.length;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(
          total <= 1 ? '' : '${_index + 1} / $total',
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
      extendBodyBehindAppBar: true,
      body: PageView.builder(
        controller: _controller,
        itemCount: total,
        onPageChanged: (value) => setState(() => _index = value),
        itemBuilder: (context, index) {
          return InteractiveViewer(
            minScale: 1,
            maxScale: 4,
            child: Center(
              child: Image.file(
                widget.files[index],
                fit: BoxFit.contain,
                errorBuilder: (context, error, stack) => const Text(
                  '这张图片打不开了',
                  style: TextStyle(color: Colors.white54, fontSize: 13),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
