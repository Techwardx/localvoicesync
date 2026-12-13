import 'package:flutter/material.dart';

import '../theme.dart';

/// 四个主页面共用的页头。
///
/// 之前「待办」用的是 `AppBar`，另外三页是自己排的 `Padding`。两者的标题
/// 落点差了一截：`AppBar` 的 title 有 16 的默认左内边距，整体又被工具栏
/// 高度（56 + 状态栏）顶着往下推，于是待办页的大标题看起来比别处更靠右下。
///
/// 统一到这个组件之后，四页标题的上沿（`AppSpace.md`）与左沿
/// （`AppSpace.pageInset`）完全一致，右侧的附属控件（状态灯 / 同步按钮）
/// 也不再影响标题本身的位置。
class PageHeader extends StatelessWidget {
  const PageHeader({
    super.key,
    required this.title,
    this.trailing,
    this.bottom = AppSpace.lg,
  });

  final String title;

  /// 右对齐的附属控件：连接状态灯、同步按钮等。
  final Widget? trailing;

  /// 标题下方留白。记录页紧接着是「切换成员」一行，用 [AppSpace.sm] 收一点。
  final double bottom;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpace.pageInset,
        AppSpace.md,
        AppSpace.pageInset,
        bottom,
      ),
      child: Row(
        children: [
          Expanded(child: Text(title, style: AppType.pageTitle)),
          ?trailing,
        ],
      ),
    );
  }
}
