import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../../core/app_lock.dart';
import '../../core/theme/app_text_styles.dart';
import '../../data/mock_data.dart';
import '../../models/models.dart';
import '../../providers/cart_provider.dart';
import '../../providers/material_pool_provider.dart';
import '../../providers/product_image_provider.dart';
import '../../widgets/app_image.dart';
import '../../widgets/dialog_helpers.dart';
import '../../widgets/image_picker_helper.dart';
import 'refund_detail_screen.dart';
import 'rate_order_screen.dart';
import 'logistics_screen.dart';
import 'complaint_screen.dart';
import 'shortcuts_sheet.dart';
import '../message/chat_screen.dart';

/// 订单详情页（严格对齐 v3.4 APK 待发货/待收货详情）
class OrderDetailScreen extends StatefulWidget {
  final ShoppingCartShop shop;
  final OrderItem item;

  const OrderDetailScreen({
    super.key,
    required this.shop,
    required this.item,
  });

  @override
  State<OrderDetailScreen> createState() => _OrderDetailScreenState();
}

class _OrderDetailScreenState extends State<OrderDetailScreen> {
  late OrderItem _item;
  late ShoppingCartShop _shop;
  bool _addressExpanded = false; // 地址区单击展开查看完整信息
  bool _orderInfoExpanded = false; // 订单信息折叠（v1.9.85 恢复：默认折叠，点标题展开）
  bool _shopDiscountExpanded = false; // 店铺优惠明细展开（v1.9.93）
  // 商品标题展开状态（v1.9.99：>16字默认折叠1行，点∨展开；key=商品标题）
  final Set<String> _expandedTitles = {};
  bool _platformCouponExpanded = false; // 平台优惠明细展开（v1.9.93）
  bool _payDiscountExpanded = false; // 支付优惠明细展开（v1.9.142）
  Timer? _countdownTimer; // 倒计时自动倒数 Timer（v1.9.151）
  String _countdownDisplay = ''; // 实时倒计时展示文本（v1.9.151）

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    _shop = widget.shop;
    _countdownDisplay =
        _item.countDown.isEmpty ? '还剩3天21小时自动确认' : _item.countDown;
    _startCountdownTimer();
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
  }

  /// 启动倒计时自动倒数 Timer（有截止时间才启动，每秒递减）
  void _startCountdownTimer() {
    _countdownTimer?.cancel();
    if (_item.countDownDeadline.isEmpty) return;
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _tickCountdown();
    });
  }

  /// 每秒递减倒计时；归零自动跳到「交易成功」（自动确认收货）
  void _tickCountdown() {
    final deadline = DateTime.tryParse(_item.countDownDeadline);
    if (deadline == null) {
      _countdownTimer?.cancel();
      _countdownTimer = null;
      return;
    }
    final remain = deadline.difference(DateTime.now());
    if (remain.isNegative) {
      // 倒计时归零 → 自动确认收货，订单跳到交易成功
      _countdownTimer?.cancel();
      _countdownTimer = null;
      if (mounted) {
        final provider = context.read<CartProvider>();
        provider.updateOrderStatus(_shop, _item, '交易成功');
        // 清空 deadline，避免下次进入重复触发；倒计时文案保留作历史记录
        provider.updateOrderItem(_item, countDownDeadline: '');
      }
      return;
    }
    final d = remain.inDays;
    final h = remain.inHours % 24;
    final m = remain.inMinutes % 60;
    final s = remain.inSeconds % 60;
    // 显示只到天+小时（v1.9.152 对齐真实淘宝）；文本没变不重建，
    // 但 Timer 每秒照跑（归零检测/自动跳交易成功不受影响）
    final text = _formatCountdown(d, h, m, s);
    if (text != _countdownDisplay) {
      setState(() {
        _countdownDisplay = text;
      });
    }
  }

  /// 倒计时文案：只显示「还剩X天Y小时自动确认」（v1.9.152 去掉分秒，
  /// 对齐真实淘宝截图「还剩4天22小时自动确认」）；内部照常倒数，
  /// 仅天=0且小时=0 的极短时长（分钟级快速验证）才降级显示分钟
  String _formatCountdown(int d, int h, int m, int s) {
    if (d > 0) return '还剩$d天$h小时自动确认';
    if (h > 0) return '还剩$h小时自动确认';
    if (m > 0) return '还剩$m分钟自动确认';
    return '还剩$s秒自动确认';
  }

  bool get _isPendingShip => _item.statusTitle.contains('待发货');

  /// 待评价订单（已交易成功待买家评价）：详情页标题/物流条对齐真实淘宝交易成功单
  bool get _isWaitRate =>
      _item.statusTitle.contains('待评价') || _shop.orderSubStatus.contains('待评价');

  /// 订单编号（订单信息行）：5127 开头 19 位
  String get _orderNo => _item.orderNo;

  /// 交易号：按支付方式取 支付宝/微信 交易号（28 位）
  String get _tradeNo => context.read<CartProvider>().tradeNoFor(_item);

  @override
  Widget build(BuildContext context) {
    context.watch<CartProvider>();
    context.watch<ProductImageProvider>();

    // 待评价订单详情标题对齐真实淘宝：交易成功
    final title = _item.statusTitle.isEmpty
        ? '订单详情'
        : _isWaitRate
            ? '交易成功'
            : _item.statusTitle;
    return Scaffold(
      backgroundColor: const Color(0xFFf5f5f5),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _buildAppBar(title),
            // v1.9.111：倒计时从状态头移出，固定在 AppBar 下方——
            // 黑色细体（对齐真实淘宝），向下滚动时保持置顶
            if (CartProvider.statusCategory(_item.statusTitle.isEmpty
                    ? _shop.orderSubStatus
                    : _item.statusTitle) ==
                '待收货')
              GestureDetector(
                onDoubleTap: _editCountdown,
                child: Container(
                  width: double.infinity,
                  color: Colors.white,
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Center(
                    child: Text(
                      _countdownDisplay.isEmpty
                          ? '还剩3天21小时自动确认'
                          : _countdownDisplay,
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF333333)),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 24),
                child: Column(
                  children: [
                    _buildStatusHeader(),
                    // v1.9.120：承诺发货行独立白卡（对齐真实淘宝待发货详情页，
                    // 绿色闪电贴图 + ›，灰条间隔）
                    if (_isPendingShip && _item.showDeliveryPromise) ...[
                      _greyBar(),
                      _buildDeliveryPromiseCard(),
                    ],
                    // 准时送达卡：独立白色框架，上下灰条间隔（可隐藏）
                    if (_item.showOnTime) ...[
                      _greyBar(),
                      _buildOnTimeCard(),
                    ],
                    _greyBar(),
                    _buildShopCard(),
                    // 店铺与商品同一框架：细分隔线衔接（同下方灰线样式）
                    _lineDivider(),
                    // v1.9.96：合并订单（同单号多商品）逐商品一张卡
                    ..._buildProductCards(),
                    _greyBar(),
                    _buildOrderInfoCard(),
                    // v1.9.112：订单信息与订单保障之间用细分隔线衔接，
                    // 与上方商品总价下方的线同款（对齐真实淘宝）
                    _lineDivider(),
                    _buildGuaranteeCard(),
                    _greyBar(),
                    _buildRecommendCard(),
                    const SizedBox(height: 12),
                  ],
                ),
              ),
            ),
            _buildBottomBar(),
          ],
        ),
      ),
    );
  }

  /// 栏目之间的灰色长条（直角通栏分隔）
  Widget _greyBar() {
    return Container(height: 10, color: const Color(0xFFf0f0f0));
  }

  /// 店铺卡与商品卡之间的细分隔线（与下方价格区灰线一致）
  Widget _lineDivider() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: const Divider(height: 1, thickness: 1, color: Color(0xFFf0f0f0)),
    );
  }

  // ============ 顶部栏 ============
  Widget _buildAppBar(String title) {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          GestureDetector(
            onTap: () => Navigator.of(context).pop(),
            child: const Icon(Icons.arrow_back_ios,
                color: Colors.black87, size: 22),
          ),
          Expanded(
            child: Text(title,
                textAlign: TextAlign.center,
                // v1.9.99：标题加大加粗（对齐真实淘宝状态页标题）
                style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w900,
                    color: Colors.black87)),
          ),
          // v1.9.127：单击 ⋯ 弹出操作菜单（编辑订单/克隆订单）；
          // 保留双击直开编辑菜单的老手势
          // v1.9.164：锁定态 ⋯ 改开快捷入口面板（纯浏览，防止误触修改）
          GestureDetector(
            onTap: () =>
                AppLock.enabled ? _openShortcutsSheet() : _showMoreActions(),
            onDoubleTap: () =>
                AppLock.enabled ? _openShortcutsSheet() : _showEditMenu(),
            child:
                const Icon(Icons.more_horiz, color: Colors.black87, size: 24),
          ),
        ],
      ),
    );
  }

  // ============ 状态头（物流行 + 地址 + 承诺发货 + 准时送达；倒计时 v1.9.111 起置顶 AppBar 下方） ============
  Widget _buildStatusHeader() {
    final provider = context.read<CartProvider>();
    final logisticsOptions = [
      '已揽件 · 预计后天送达',
      '运输中 · 预计明天送达',
      '派送中 · 快递员正在派送',
      '已签收 · 包裹已到达',
      '已到达代收点',
      '物流异常 · 请联系快递员',
    ];
    // v1.9.134：待发货/待付款不显示物流横幅行（真实淘宝待发货详情页地址卡上方无此行）
    final category = CartProvider.statusCategory(
        _item.statusTitle.isEmpty ? _shop.orderSubStatus : _item.statusTitle);
    final showLogisticsRow = category != '待发货' && category != '待付款';
    // 物流阶段图标/标签
    final stage = _logisticsStage();
    return Container(
      width: double.infinity,
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // v1.9.111：倒计时已移至 AppBar 下方置顶（黑色细体），此处不再显示
                    // ============ v1.9.173：物流状态卡（对齐真实淘宝新版布局）============
          // 已发货/运输中/派送中：状态大字(黑) + 最新动态小字 + 竖向虚线 + 「送至」地址
          // 已签收：状态大字(橙) + 地址并入状态行（对齐真实淘宝已签收单）
          if (showLogisticsRow)
            GestureDetector(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(
                    builder: (_) => LogisticsScreen(
                        item: _item, shopName: _shop.shopName)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 状态行：图标 + 状态大字（签收橙 / 其余黑）+ 查看箭头
                  Row(
                    children: [
                      Image.asset(
                          stage.$1.contains('签收')
                              ? 'assets/images/icons/logistics_signed.png'
                              : 'assets/images/icons/logistics_truck.png',
                          width: stage.$1.contains('签收') ? 21 : 24,
                          height: 21),
                      const SizedBox(width: 8),
                      Expanded(
                        child: GestureDetector(
                          onDoubleTap: () => _showOptionPicker(
                            title: '修改物流状态',
                            options: logisticsOptions,
                            currentValue: _item.logistics,
                            onSave: (v) =>
                                provider.updateOrderItem(_item, logistics: v),
                          ),
                          child: Text.rich(
                            TextSpan(children: [
                              TextSpan(
                                text: stage.$1,
                                style: TextStyle(
                                    fontSize:
                                        stage.$1.contains('签收') ? 14 : 16,
                                    color: stage.$1.contains('签收')
                                        ? const Color(0xFFFF5000)
                                        : const Color(0xFF1A1A1A),
                                    fontWeight: FontWeight.w600),
                              ),
                              // 已签收：地址并入状态行
                              if (stage.$1.contains('签收'))
                                TextSpan(
                                  text:
                                      '  ${_item.address.isEmpty ? '中房大厦C座1001' : _item.address.replaceAll('\n', ' ')}',
                                  style: const TextStyle(
                                      fontSize: 14,
                                      color: Color(0xFF1A1A1A),
                                      fontWeight: FontWeight.w500),
                                ),
                            ]),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      if (!stage.$1.contains('签收'))
                        const Text('查看',
                            style: TextStyle(
                                fontSize: 12, color: Color(0xFF999999))),
                      const Icon(Icons.chevron_right,
                          size: 16, color: Color(0xFFCCCCCC)),
                    ],
                  ),
                  // 已发货/运输中：最新物流动态小字（同步最新轨迹）
                  if (!stage.$1.contains('签收'))
                    Padding(
                      padding: const EdgeInsets.only(left: 32, top: 5),
                      child: Text(
                        _latestTraceText(),
                        style: const TextStyle(
                            fontSize: 13, color: Color(0xFF999999)),
                      ),
                    ),
                  // 已发货/运输中：竖向虚线（卡车图标正下方 → 地址图标）
                  if (!stage.$1.contains('签收'))
                    Padding(
                      padding: const EdgeInsets.only(left: 25, top: 5),
                      child: SizedBox(
                        width: 2,
                        height: 20,
                        child: CustomPaint(
                            painter: _DashVerticalLinePainter()),
                      ),
                    ),
                ],
              ),
            ),
          if (showLogisticsRow) const SizedBox(height: 14),
          // 地址区（单击展开/收起，双击编辑）
          GestureDetector(
            onTap: () => setState(() => _addressExpanded = !_addressExpanded),
            onDoubleTap: () => _editText(
                '修改地址（第一行收件人，第二行起地址）', '${_item.receiver}\n${_item.address}',
                (v) {
              final lines = v
                  .split('\n')
                  .map((l) => l.trim())
                  .where((l) => l.isNotEmpty)
                  .toList();
              if (lines.isNotEmpty) {
                provider.updateOrderItem(_item, receiver: lines.first);
              }
              if (lines.length > 1) {
                provider.updateOrderItem(_item,
                    address: lines.sublist(1).join('\n'));
              }
            }, maxLines: 3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 地址行：已发货/运输中带「送至」前缀 + 定位图标；已签收已并入状态行
                if (!stage.$1.contains('签收')) ...[
                  Row(
                    children: [
                      Image.asset('assets/images/icon_location.png',
                          width: 16, height: 18),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          '送至 ${_item.address.isEmpty ? '中房大厦C座1001' : _item.address.replaceAll('\n', ' ')}',
                          style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w500,
                              color: Color(0xFF1A1A1A)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                ],
                Row(
                  children: [
                    Text(
                      _item.receiver.isEmpty ? '黑山灰' : _item.receiver,
                      maxLines: 1,
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF666666)),
                    ),
                    Text(' ${_maskPhone()}',
                        style:
                            const TextStyle(fontSize: 12, color: Color(0xFF666666))),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        border: Border.all(color: const Color(0xFFE0E0E0)),
                        borderRadius: BorderRadius.circular(2),
                      ),
                      child: const Text('号码保护中',
                          style: TextStyle(
                              fontSize: 10, color: Color(0xFF999999))),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                        border: Border.all(
                            color: const Color(0xFFFF5000), width: 0.8),
                        borderRadius: BorderRadius.circular(3),
                      ),
                      child: const Text('取件出示虚拟号 ›',
                          style: TextStyle(
                              fontSize: 11, color: Color(0xFFFF5000))),
                    ),
                    const Spacer(),
                    Icon(
                      _addressExpanded
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                      size: 16,
                      color: const Color(0xFFBBBBBB),
                    ),
                  ],
                ),
                // 展开区：完整收货信息
                AnimatedCrossFade(
                  firstChild: const SizedBox(width: double.infinity),
                  secondChild: Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(top: 10),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8F8F8),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _addrInfoRow('收货人',
                            _item.receiver.isEmpty ? '黑山灰' : _item.receiver),
                        const SizedBox(height: 6),
                        _addrInfoRow('手机号', '${_maskPhone()}（号码保护中）'),
                        const SizedBox(height: 6),
                        _addrInfoRow(
                            '收货地址',
                            _item.address.isEmpty
                                ? '中房大厦C座1001'
                                : _item.address.replaceAll('\n', ' ')),
                        const SizedBox(height: 6),
                        _addrInfoRow('虚拟号', '${_maskPhone()}（取件出示）'),
                      ],
                    ),
                  ),
                  crossFadeState: _addressExpanded
                      ? CrossFadeState.showSecond
                      : CrossFadeState.showFirst,
                  duration: const Duration(milliseconds: 200),
                ),
              ],
            ),
          ),
// v1.9.120：承诺发货行移出地址卡，独立白卡见 _buildDeliveryPromiseCard
        ],
      ),
    );
  }

  // ============ 承诺发货卡（v1.9.121：高清圆环闪电贴图 + 深黑粗体，可带灰色副标题） ============
  Widget _buildDeliveryPromiseCard() {
    final provider = context.read<CartProvider>();
    return Container(
      width: double.infinity,
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          const Image(
              image: AssetImage('assets/images/icons/bolt_promise.png'),
              width: 17,
              height: 17),
          const SizedBox(width: 8),
          Expanded(
            // 双击改主文案，长按改副标题（清空即隐藏副标题）
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onDoubleTap: () =>
                  _editText('修改发货承诺', _item.deliveryPromise, (v) {
                provider.updateOrderItem(_item, deliveryPromise: v);
              }),
              onLongPress: () =>
                  _editText('修改承诺副标题（清空隐藏）', _item.deliveryPromiseSub, (v) {
                provider.updateOrderItem(_item, deliveryPromiseSub: v);
              }),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _item.deliveryPromise.isEmpty
                        ? '承诺48小时内发货'
                        : _item.deliveryPromise,
                    style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF101010)),
                  ),
                  if (_item.deliveryPromiseSub.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        _item.deliveryPromiseSub,
                        style: const TextStyle(
                            fontSize: 12, color: Color(0xFF999999)),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const Icon(Icons.chevron_right, size: 16, color: Color(0xFF999999)),
        ],
      ),
    );
  }

  // ============ 准时送达卡（独立白色框架，上下灰条间隔，单排/双排两种样式可选） ============
  int get _onTimeStyle => _item.onTimeStyle >= 0
      ? _item.onTimeStyle
      : _item.title.hashCode.abs() % 2;

  String get _onTimeMainText {
    final t = _item.onTimeText;
    if (t.isEmpty || t == '准时送达') {
      return _onTimeStyle == 0 ? '预计明天送达' : '承诺08月30日送货上门';
    }
    return t;
  }

  Widget _buildOnTimeCard() {
    final provider = context.read<CartProvider>();
    // v1.9.99：图标换用户提供的 UI 贴图，字体加大（对齐真实淘宝准时达卡）
    const textStyle = TextStyle(
        fontSize: 15, fontWeight: FontWeight.w600, color: Color(0xFF1A1A1A));
    const clockIcon = Image(
        image: AssetImage('assets/images/icons/ontime_clock.png'),
        width: 18,
        height: 18);
    const boxIcon = Image(
        image: AssetImage('assets/images/icons/ontime_box.png'),
        width: 18,
        height: 18);
    if (_onTimeStyle == 0) {
      // 样式0：单排「预计XX送达」+ 箭头
      return Container(
        width: double.infinity,
        color: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: GestureDetector(
          onDoubleTap: () => _editText('修改准时送达文字', _item.onTimeText, (v) {
            provider.updateOrderItem(_item, onTimeText: v);
          }),
          child: Row(
            children: [
              clockIcon,
              const SizedBox(width: 8),
              Expanded(
                child: Text(_onTimeMainText, style: textStyle),
              ),
              const Icon(Icons.chevron_right,
                  size: 16, color: Color(0xFF999999)),
            ],
          ),
        ),
      );
    }
    // 样式1：双排「承诺XX送货上门」/「送货上门」（中间细分隔线）
    return Container(
      width: double.infinity,
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(
        children: [
          GestureDetector(
            onDoubleTap: () => _editText('修改准时送达文字', _item.onTimeText, (v) {
              provider.updateOrderItem(_item, onTimeText: v);
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: [
                  clockIcon,
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(_onTimeMainText, style: textStyle),
                  ),
                ],
              ),
            ),
          ),
          const Divider(height: 1, thickness: 1, color: Color(0xFFf0f0f0)),
          GestureDetector(
            onDoubleTap: () => _editText('修改第二行文字', _item.onTimeText2, (v) {
              provider.updateOrderItem(_item, onTimeText2: v);
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: [
                  boxIcon,
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _item.onTimeText2.isEmpty ? '送货上门' : _item.onTimeText2,
                      style: textStyle,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 状态头物流条文字：交易成功/待评价对齐真实淘宝（"已签收  黑山灰 送至 …"），
  /// 待发货=备货文案，其余状态沿用物流文字
  String get _bannerLogisticsText {
    final l = _item.logistics;
    final category = CartProvider.statusCategory(
        _item.statusTitle.isEmpty ? _shop.orderSubStatus : _item.statusTitle);
    if (_isWaitRate || category == '已完成') {
      if (l.contains('签收')) return l;
      final recv = _item.receiver.isEmpty ? '黑山灰' : _item.receiver;
      final addr = _item.address.isEmpty
          ? '中房大厦C座1001'
          : _item.address.replaceAll('\n', ' ');
      return '$recv ${_maskPhone()} 送至 $addr';
    }
    if (category == '待发货' || category == '待付款') {
      // 未发货不展示物流（对齐真实淘宝），备货文案
      return '商家正在备货，将在承诺时间内尽快发货';
    }
    // v1.9.172：从真实轨迹提炼「包裹清关中.」式小字（对齐真实淘宝物流条副标题）
    final sub = _subTextFromTraces();
    if (sub.isNotEmpty) return sub;
    return l.isEmpty ? '包裹正在运输途中，请耐心等待' : l;
  }

  /// 从抓包/联网轨迹首条提炼「包裹清关中.」式小字（对齐真实淘宝物流条副标题）
  String _subTextFromTraces() {
    final raw = _item.logisticsTraces ?? '';
    if (raw.isEmpty) return '';
    try {
      final list = jsonDecode(raw) as List;
      if (list.isEmpty) return '';
      final firstText = (list.first['text'] ?? '').toString();
      if (firstText.contains('清关')) return '包裹清关中.';
      if (firstText.contains('签收')) return '包裹已签收.';
      if (firstText.contains('派送') || firstText.contains('派件')) return '包裹派送中.';
      if (firstText.contains('揽收') || firstText.contains('揽件')) return '包裹已揽收.';
      return '包裹运输中.';
    } catch (_) {
      return '';
    }
  }

  /// v1.9.173：抓包/联网轨迹首条（最新）文案，清洗掉 [中国]/[日本] 等方括号前缀
  String _firstTraceText() {
    final raw = _item.logisticsTraces ?? '';
    if (raw.isEmpty) return '';
    try {
      final list = jsonDecode(raw) as List;
      if (list.isEmpty) return '';
      final t = (list.first['text'] ?? '').toString();
      return t.replaceAll(RegExp(r'\[[^\]]*\]'), '').trim();
    } catch (_) {
      return '';
    }
  }

  /// v1.9.173：状态卡「最新物流动态」小字，对齐真实淘宝物流条副标题文案
  /// （等待揽收中 / 包裹清关中 / 包裹派送中 / 包裹已签收 / 包裹已揽收）
  String _latestTraceText() {
    final trace = _firstTraceText();
    if (trace.isNotEmpty) {
      if (trace.contains('签收')) return '包裹已签收';
      if (trace.contains('派送') || trace.contains('派件')) return '包裹派送中';
      if (trace.contains('清关')) return '包裹清关中';
      if (trace.contains('揽收') || trace.contains('揽件')) return '包裹已揽收';
      if (trace.contains('出库')) return '等待揽收中';
      if (trace.contains('起飞') || trace.contains('落地')) return '包裹运输中';
      return trace;
    }
    // 无轨迹兜底：按状态词
    final l = _item.logistics;
    if (l.contains('揽件')) return '等待揽收中';
    if (l.contains('派送')) return '包裹派送中';
    if (l.contains('签收')) return '包裹已签收';
    if (l.contains('异常')) return '物流异常';
    return '包裹运输中';
  }

  /// 根据物流文字推断阶段标签和图标
  (String, IconData) _logisticsStage() {
    final l = _item.logistics;
    final t = _item.statusTitle;
    final category =
        CartProvider.statusCategory(t.isEmpty ? _shop.orderSubStatus : t);
    // 交易成功/待评价订单物流条固定为已签收（对齐真实淘宝交易成功单）
    // v1.9.86：不再只看待评价——退款等状态改成交易成功后同样是已签收
    if (_isWaitRate || category == '已完成') {
      return ('已签收', Icons.check_circle);
    }
    // 待发货/待付款：固定等待发货（v1.9.86 修复：'待发货'含'发货'曾被误判成运输中）
    if (category == '待发货' || category == '待付款') {
      return ('等待发货', Icons.access_time);
    }
    // v1.9.173：优先从最新轨迹判断阶段（同步最新物流信息）
    final trace = _firstTraceText();
    if (trace.isNotEmpty) {
      if (trace.contains('签收')) return ('已签收', Icons.check_circle);
      if (trace.contains('派送') || trace.contains('派件')) {
        return ('派送中', Icons.electric_moped_outlined);
      }
      if (trace.contains('揽收') || trace.contains('揽件')) {
        return ('已揽件', Icons.inventory_2_outlined);
      }
    }
    if (l.contains('揽件')) {
      return ('已揽件', Icons.inventory_2_outlined);
    }
    if (l.contains('派送')) {
      return ('派送中', Icons.electric_moped_outlined);
    }
    if (l.contains('签收') || t.contains('签收')) {
      return ('已签收', Icons.check_circle);
    }
    // v1.9.172：订单状态为「已发货」（发货后仍在运输/清关），物流条标题
    // 对齐真实淘宝显示「已发货」，不再笼统显示「运输中」（用户反馈对不上）
    if (t.contains('发货')) {
      return ('已发货', Icons.local_shipping_outlined);
    }
    if (l.contains('异常')) {
      return ('物流异常', Icons.error_outline);
    }
    return ('运输中', Icons.local_shipping_outlined);
  }

  // ============ 店铺卡片 ============
  Widget _buildShopCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // 商家头像：双击从手机相册选择
              GestureDetector(
                onDoubleTap: () => _pickShopAvatar(),
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: const BoxDecoration(
                    color: Color(0xFFff0036),
                    shape: BoxShape.circle,
                  ),
                  child: ClipOval(
                    child: _shopAvatar(),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    GestureDetector(
                      onDoubleTap: () =>
                          _editText('修改店铺名', _shop.shopName, (v) {
                        context
                            .read<CartProvider>()
                            .updateShop(_shop, shopName: v);
                      }),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(_shop.shopName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 15, fontWeight: FontWeight.bold)),
                          ),
                          // v1.9.99：店名右侧 > 箭头已删（用户要求）
                        ],
                      ),
                    ),
                    const SizedBox(height: 3),
                    // 店名下方信息行：6 种样式可选（双击切换），对标真实淘宝
                    _shopInfoLine(),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // 进店逛逛：无边框，仅文字 + 箭头（对齐真实淘宝订单详情）
              const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('进店逛逛',
                      style: TextStyle(
                          color: Color(0xFF333333),
                          fontSize: 12,
                          fontWeight: FontWeight.w500)),
                  Icon(Icons.chevron_right, color: Color(0xFF999999), size: 16),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ---- 店名下方信息行：6 种样式可选（-1=按店名随机），双击弹出切换 ----
  static const List<String> _shopLineOptions = [
    '随机（按店名）',
    '★星级 + 粉丝数',
    '88VIP好评率 + 平均退款时长',
    '88VIP好评率 + 客服满意度',
    '好评率 + 平均退款时长',
    '90天新增好评 + 平均退款时长',
    '90天新增好评',
  ];

  int get _shopLineStyle => _shop.shopLineStyle >= 0
      ? _shop.shopLineStyle
      : _shop.shopName.hashCode.abs() % 6;

  /// 90天新增好评条数：按店名稳定生成 20~99
  int get _shopNewReviews => 20 + _shop.shopName.hashCode.abs() % 80;

  void _pickShopLineStyle() {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    DialogHelpers.showOptionPicker(
      context,
      title: '店铺信息行样式',
      options: _shopLineOptions,
      currentValue: _shopLineOptions[_shop.shopLineStyle + 1],
    ).then((v) {
      if (v == null) return;
      final idx = _shopLineOptions.indexOf(v);
      context.read<CartProvider>().updateShop(_shop, shopLineStyle: idx - 1);
    });
  }

  Widget _shopInfoLine() {
    const grey = TextStyle(fontSize: 11, color: Color(0xFF999999));
    Widget child;
    switch (_shopLineStyle) {
      case 0:
        child = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ...List.generate(
                5,
                (_) =>
                    const Icon(Icons.star, color: Color(0xFFFF5000), size: 12)),
            const SizedBox(width: 3),
            Text('${_shop.fansCount}粉丝',
                style: grey, maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
        );
        break;
      case 1:
        child = Text('88VIP好评率${_shop.goodRate}，平均17小时退款',
            style: grey, maxLines: 1, overflow: TextOverflow.ellipsis);
        break;
      case 2:
        child = Text('88VIP好评率${_shop.goodRate}，客服满意度${_shop.csRate}',
            style: grey, maxLines: 1, overflow: TextOverflow.ellipsis);
        break;
      case 3:
        child = Text('好评率${_shop.goodRate}，平均21小时退款',
            style: grey, maxLines: 1, overflow: TextOverflow.ellipsis);
        break;
      case 4:
        child = Text('90天新增$_shopNewReviews条好评，平均2天退款',
            style: grey, maxLines: 1, overflow: TextOverflow.ellipsis);
        break;
      default:
        child = Text('90天新增$_shopNewReviews条好评',
            style: grey, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    return GestureDetector(onDoubleTap: _pickShopLineStyle, child: child);
  }

  /// 商家头像显示（v1.9.146 订单级头像）：
  /// 优先级 订单级手动覆盖 > 订单级抓包头像 > 店铺级手动覆盖 >
  /// 店铺级抓包头像 > 淘宝默认店标。真实淘宝按订单存下单时的店铺头像
  /// 快照，同店不同订单头像可以不一样，店铺组级头像兜底旧数据。
  Widget _shopAvatar() {
    // 本订单手动换的头像（双击头像选相册，按订单号存）
    final orderOverride = context
        .watch<ProductImageProvider>()
        .imageFor('shop_avatar:order:$_orderNo');
    if (orderOverride != null) {
      return AppImage(url: orderOverride, width: 30, height: 30);
    }
    // 本订单抓包/预置的订单级头像
    if (_item.shopAvatar.isNotEmpty) {
      return AppImage(url: _item.shopAvatar, width: 30, height: 30);
    }
    // 店铺级手动覆盖（旧版按店铺名存，全店订单共享）
    final override = context
        .watch<ProductImageProvider>()
        .imageFor('shop_avatar:${_shop.shopName}');
    if (override != null) {
      return AppImage(url: override, width: 30, height: 30);
    }
    // v1.9.78：抓包真实店铺头像（店铺组级）
    if (_shop.shopAvatar.isNotEmpty) {
      return AppImage(url: _shop.shopAvatar, width: 30, height: 30);
    }
    // v1.9.109：无头像店铺显示淘宝通用默认店标（橙色小店图标，对齐
    // 真实淘宝搜索结果/订单页的默认头像），不再用红圆白心
    return Image.asset('assets/images/shop_default.png',
        width: 30, height: 30, fit: BoxFit.cover);
  }

  Future<void> _pickShopAvatar() async {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    try {
      final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (picked == null) return;
      final dir = await getApplicationDocumentsDirectory();
      final saveDir = Directory('${dir.path}/shop_avatars');
      if (!saveDir.existsSync()) saveDir.createSync(recursive: true);
      final ext = picked.path.contains('.')
          ? picked.path.substring(picked.path.lastIndexOf('.'))
          : '.jpg';
      final fileName = 'shop_${DateTime.now().millisecondsSinceEpoch}$ext';
      await File(picked.path).copy('${saveDir.path}/$fileName');
      if (!mounted) return;
      // v1.9.102：存相对 Documents 路径——自签重装容器变化后头像不丢
      // v1.9.146：改按订单号存——同店不同订单头像可以不一样（真实淘宝
      // 按订单存店铺头像快照），双击只影响当前这一个订单
      await context
          .read<ProductImageProvider>()
          .setOverride('shop_avatar:order:$_orderNo', 'shop_avatars/$fileName');
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('商家头像已替换'), duration: Duration(seconds: 1)),
      );
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('图片选择失败')),
      );
    }
  }

  // ============ 商品卡片 ============
  /// 同订单（同单号）的全部商品（v1.9.96：合并订单详情显示全部商品卡）
  List<OrderItem> get _orderItems {
    final list = _shop.items
        .where((e) => e.orderNo.isNotEmpty && e.orderNo == _item.orderNo)
        .toList();
    return list.isEmpty ? [_item] : list;
  }

  /// 商品卡"实付价"行的单价：抓包新数据 price 本就是单价（如 32×2）；
  /// 但旧数据/手动录入的订单 price 可能存的是整单总价（如 99×2），
  /// 此时自动 ÷quantity 还原单价，对齐真实淘宝"¥32×2"而非"¥99×2"。
  /// v1.9.96：实付价不含运费——price≈actualTotal（整单实付，含运费）时
  /// 先把运费剥掉再 ÷数量（旧数据 price 被运费污染过的也能显示对）。
  double _unitPriceOf(OrderItem it) {
    if (it.quantity > 1) {
      // 优先用 actualTotal 判断（整单实付，含运费，最准）
      if (_shop.actualTotal > 0) {
        // price ≈ actualTotal → price 是总价（含运费）：剥运费后 ÷quantity
        if ((it.price - _shop.actualTotal).abs() < 1.0) {
          final ship = it.showShippingFee ? it.shippingFee : 0.0;
          return (it.price - ship) / it.quantity;
        }
        // price × qty ≈ actualTotal → price 是单价，直接用
        if ((it.price * it.quantity - _shop.actualTotal).abs() < 1.0) {
          return it.price;
        }
      }
      // actualTotal 缺失时退而用 productTotal（原价×数量，不含运费）
      if (it.productTotal > 0) {
        if ((it.price - it.productTotal).abs() < 1.0) {
          return it.price / it.quantity;
        }
      }
    }
    return it.price;
  }

  /// 同订单全部商品卡（v1.9.96：合并订单每商品一张卡，价格区只跟最后一张）
  List<Widget> _buildProductCards() {
    final items = _orderItems;
    final out = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      if (i > 0) out.add(_lineDivider());
      out.add(
          _buildProductCard(items[i], withPriceSection: i == items.length - 1));
    }
    return out;
  }

  Widget _buildProductCard(OrderItem it, {bool withPriceSection = true}) {
    final override = context.watch<ProductImageProvider>().imageFor(it.title);
    final imageUrl = override ?? it.imageUrl;
    // v1.9.108：灰色单价（优惠前单价=商品总价÷数量）提到外层，
    // 右侧价格/数量列移出标题行（规格/标签才能紧贴标题）
    final unitOriginal = it.productTotal > 0
        ? it.productTotal / (it.quantity > 0 ? it.quantity : 1)
        : _unitPriceOf(it);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      color: Colors.white,
      child: Column(
        children: [
          // v1.9.107：IntrinsicHeight+stretch 让右侧内容列至少撑到
          // 图高（90），Spacer 把"实付价"行压到与商品图底边对齐
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // v1.9.107：Align 给图片松约束，防止 stretch 把 90x90 拉高
                Align(
                  alignment: Alignment.topCenter,
                  child: GestureDetector(
                    onDoubleTap: () => _pickProductImage(it),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: AppImage(
                        url: imageUrl,
                        width: 90,
                        height: 90,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  // v1.9.108：右侧拆「内容列 + 价格/数量列」——灰色单价/xN
                  // 移出标题行，规格/标签行紧贴标题（间距 2），Spacer 把
                  // "实付价"行压到与商品图底边对齐（对齐真实淘宝）
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // v1.9.99：标题>16字默认折叠1行（∨按钮展开）
                            Builder(builder: (context) {
                              final collapsible = it.title.length > 16;
                              final expanded =
                                  _expandedTitles.contains(it.title);
                              return Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: GestureDetector(
                                      onDoubleTap: () =>
                                          _editText('修改商品标题', it.title, (v) {
                                        context
                                            .read<CartProvider>()
                                            .updateOrderItem(it, title: v);
                                      }),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: Text(it.title,
                                                maxLines:
                                                    collapsible && !expanded
                                                        ? 1
                                                        : 3,
                                                overflow: TextOverflow.ellipsis,
                                                style: AppTextStyles.small),
                                          ),
                                          if (collapsible)
                                            GestureDetector(
                                              onTap: () => setState(() {
                                                expanded
                                                    ? _expandedTitles
                                                        .remove(it.title)
                                                    : _expandedTitles
                                                        .add(it.title);
                                              }),
                                              child: Icon(
                                                expanded
                                                    ? Icons.keyboard_arrow_up
                                                    : Icons.keyboard_arrow_down,
                                                size: 16,
                                                color: const Color(0xFF999999),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              );
                            }),
                            // v1.9.107："默认规格"不显示（与列表页一致）
                            if (it.configuration.isNotEmpty &&
                                it.configuration != '默认规格') ...[
                              const SizedBox(height: 2),
                              GestureDetector(
                                onDoubleTap: () =>
                                    _editText('修改规格', it.configuration, (v) {
                                  context
                                      .read<CartProvider>()
                                      .updateOrderItem(it, configuration: v);
                                }),
                                child: Text(it.configuration,
                                    style: AppTextStyles.minSub),
                              ),
                            ],
                            const SizedBox(height: 2),
                            // v1.9.109：绿标只显示一行（对齐真实淘宝）——按宽度容纳
                            // 尽可能多的完整标签，放不下的截断，› 固定在行尾跟行
                            if (it.displayTags.isNotEmpty)
                              LayoutBuilder(builder: (context, cons) {
                                const tagStyle = TextStyle(
                                    color: Color(0xFF00A870), fontSize: 10);
                                const spacing = 6.0;
                                const chevW = 13.0;
                                final shown = <String>[];
                                var used = 0.0;
                                for (final t in it.displayTags) {
                                  final tp = TextPainter(
                                      text: TextSpan(text: t, style: tagStyle),
                                      textDirection: TextDirection.ltr,
                                      maxLines: 1)
                                    ..layout();
                                  final w =
                                      tp.width + (shown.isEmpty ? 0 : spacing);
                                  // 至少保留一个标签；其余放不下就截断
                                  if (shown.isNotEmpty &&
                                      used + w + chevW > cons.maxWidth) {
                                    break;
                                  }
                                  shown.add(t);
                                  used += w;
                                }
                                return Row(
                                  children: [
                                    for (var i = 0; i < shown.length; i++) ...[
                                      if (i > 0) const SizedBox(width: spacing),
                                      Text(shown[i], style: tagStyle),
                                    ],
                                    const Icon(Icons.chevron_right,
                                        size: 13, color: Color(0xFF00A870)),
                                  ],
                                );
                              }),
                            // v1.9.107：Spacer 把实付价行压到商品图底边
                            const Spacer(),
                            Row(
                              children: [
                                const Text('实付价 ',
                                    style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: Color(0xFFff5000))),
                                // v1.9.112：实付价金额调小调细（对齐真实淘宝 ¥85 样式，
                                // 与下方实付款大小区分开）
                                const Text('¥',
                                    style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                        color: Color(0xFFff5000))),
                                // v1.9.90：商品卡显示单价，对齐真实淘宝 ¥33×3 而非 ¥99×3。
                                // v1.9.96：实付价不含运费（旧数据 price 含运费时自动剥掉）
                                // v1.9.97：双击金额=直接改该商品实付价（多商品订单各改各的）
                                GestureDetector(
                                  onDoubleTap: () =>
                                      _editNumber('修改实付价（不含运费）', it.price, (v) {
                                    context
                                        .read<CartProvider>()
                                        .updateOrderItem(it, price: v);
                                  }),
                                  child: Text(
                                      _unitPriceOf(it).toStringAsFixed(2),
                                      style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                          color: Color(0xFFff5000))),
                                ),
                                // v1.9.146：店铺/平台/支付优惠全部隐藏时，
                                // 价格明细入口一并隐藏（没有可展开的优惠就没意义了）
                                if (_item.showShopDiscount ||
                                    _item.showPlatformCoupon ||
                                    _item.showPayDiscount) ...[
                                  const SizedBox(width: 6),
                                  // v1.9.107：价格明细改灰色细体（对齐真实淘宝）
                                  // v1.9.167：价格明细随实付价一并改橙色
                                  const Text('价格明细',
                                      style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w400,
                                          color: Color(0xFFff5000))),
                                  const Icon(Icons.chevron_right,
                                      size: 12, color: Color(0xFFff5000)),
                                ],
                                const Spacer(),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      // v1.9.108：右侧灰色单价（优惠前）+ 数量 xN 独立列，
                      // 顶部对齐、不参与内容流，规格/标签才能紧贴标题
                      Align(
                        alignment: Alignment.topRight,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                                '¥${unitOriginal.toStringAsFixed(2).replaceAll(RegExp(r'\.00$'), '')}',
                                style: const TextStyle(
                                    fontSize: 13, color: Color(0xFF666666))),
                            const SizedBox(height: 10),
                            // 数量双击可改（x1、x2…）
                            GestureDetector(
                              onDoubleTap: () => _editNumber(
                                  '修改数量', it.quantity.toDouble(), (v) {
                                context.read<CartProvider>().updateOrderItem(it,
                                    quantity: v.round() < 1 ? 1 : v.round());
                              }),
                              child: Text('x${it.quantity}',
                                  style: AppTextStyles.minSub),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              // v1.9.97：更换款式（对齐真实淘宝，橙色带框；点击=改规格）
              // v1.9.98：默认隐藏，⋯菜单「显示更换款式」开关打开才显示
              if (it.showStyleBtn && it.configuration.isNotEmpty) ...[
                _orangeOutlineBtn('更换款式',
                    onTap: () => _editText('更换款式', it.configuration, (v) {
                          context
                              .read<CartProvider>()
                              .updateOrderItem(it, configuration: v);
                        })),
                const SizedBox(width: 8),
              ],
              _outlineBtn('加入购物车', onTap: () => _reAddToCart(it)),
              const SizedBox(width: 8),
              // 对齐真实淘宝：待发货=申请退款，已发货/完成=申请售后，统一灰框黑字
              _outlineBtn(_isPendingShip ? '申请退款' : '申请售后',
                  onTap: () => _gotoRefund(it)),
            ],
          ),
          // v1.9.83：删除商品卡「加入购物车/申请售后」按钮下方那条空白虚线分隔线
          // v1.9.85：赠品栏（对齐真实淘宝：赠品 | 1件 + 缩略图 + >；双击编辑件数，0=隐藏）
          if (it.giftCount > 0) _giftRow(it),
          if (withPriceSection) ..._priceSectionChildren(),
        ],
      ),
    );
  }

  Future<void> _pickProductImage(OrderItem it) async {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    try {
      final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (picked == null) return;
      final dir = await getApplicationDocumentsDirectory();
      final saveDir = Directory('${dir.path}/product_images');
      if (!saveDir.existsSync()) saveDir.createSync(recursive: true);
      final ext = picked.path.contains('.')
          ? picked.path.substring(picked.path.lastIndexOf('.'))
          : '.jpg';
      final fileName = 'product_${DateTime.now().millisecondsSinceEpoch}$ext';
      await File(picked.path).copy('${saveDir.path}/$fileName');
      if (!mounted) return;
      // v1.9.102：存相对 Documents 路径——自签重装容器变化后图片不丢
      final rel = 'product_images/$fileName';
      await context.read<ProductImageProvider>().setOverride(it.title, rel);
      context.read<CartProvider>().updateOrderItem(it, imageUrl: rel);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('商品图已替换'), duration: Duration(seconds: 1)),
      );
    } catch (_) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('图片选择失败')),
      );
    }
  }

  /// 把该订单商品重新加回购物车（再次购买）
  void _reAddToCart(OrderItem it) {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    context.read<CartProvider>().addToCart(
          shopName: _shop.shopName,
          title: it.title,
          price: it.price,
          imageUrl: it.imageUrl,
          spec: it.configuration,
          quantity: it.quantity,
        );
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('已加入购物车'),
        duration: Duration(seconds: 1),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// 申请售后：进入退款/售后详情页
  void _gotoRefund(OrderItem it) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => RefundDetailScreen(shop: _shop, item: it),
      ),
    );
  }

  /// 赠品栏（v1.9.85）：对齐真实淘宝——左"赠品"，右"N件 + 缩略图 + >"
  /// 单击=编辑赠品件数（输入 0 隐藏），双击=换赠品图，长按=编辑赠品名
  Widget _giftRow(OrderItem it) {
    return GestureDetector(
      onTap: () => _editNumber('修改赠品件数（0=隐藏赠品栏）', it.giftCount.toDouble(), (v) {
        context.read<CartProvider>().updateOrderItem(it, giftCount: v.round());
      }),
      onDoubleTap: () => _pickGiftImage(it),
      onLongPress: () => _editText('修改赠品名称', it.giftTitle, (v) {
        context.read<CartProvider>().updateOrderItem(it, giftTitle: v);
      }),
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 12),
        child: Row(
          children: [
            const Text('赠品',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Colors.black87)),
            const Spacer(),
            Text('${it.giftCount}件',
                style: const TextStyle(fontSize: 13, color: Color(0xFF666666))),
            const SizedBox(width: 8),
            // v1.9.102：多张赠品缩略图（抓包 gifts 数组全量），
            // 最多展示 3 张；无图时灰色占位——之前只显示 1 张导致"赠品显示不全"
            for (final g in _giftThumbs(it).take(3))
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: AppImage(url: g, width: 26, height: 26),
                ),
              ),
            if (_giftThumbs(it).isEmpty)
              Container(
                width: 26,
                height: 26,
                margin: const EdgeInsets.only(left: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFF2F2F4),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: const Icon(Icons.card_giftcard,
                    size: 16, color: Color(0xFFbbbbbb)),
              ),
            const Icon(Icons.chevron_right, color: Color(0xFFcccccc), size: 18),
          ],
        ),
      ),
    );
  }

  /// 赠品缩略图列表：giftImages（抓包多图）优先，空时回退 giftImage 单图。
  /// v1.9.104：图片数量少于赠品件数时循环重复填充（旧抓包数据 gifts 数组
  /// 只存了 1 张图，导致"2件赠品只显示 1 张"）；上限 3 张
  List<String> _giftThumbs(OrderItem it) {
    final base = it.giftImages.isNotEmpty
        ? it.giftImages
        : (it.giftImage.isNotEmpty ? [it.giftImage] : const <String>[]);
    if (base.isEmpty) return const [];
    final target = it.giftCount.clamp(1, 3);
    if (base.length >= target) return base;
    return [for (var i = 0; i < target; i++) base[i % base.length]];
  }

  /// 换赠品缩略图（双击赠品行触发）
  Future<void> _pickGiftImage(OrderItem it) async {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    try {
      final picked = await ImagePicker().pickImage(source: ImageSource.gallery);
      if (picked == null) return;
      final dir = await getApplicationDocumentsDirectory();
      final saveDir = Directory('${dir.path}/gift_images');
      if (!saveDir.existsSync()) saveDir.createSync(recursive: true);
      final ext = picked.path.contains('.')
          ? picked.path.substring(picked.path.lastIndexOf('.'))
          : '.jpg';
      final fileName = 'gift_${DateTime.now().millisecondsSinceEpoch}$ext';
      await File(picked.path).copy('${saveDir.path}/$fileName');
      if (!mounted) return;
      // v1.9.102：存相对 Documents 路径——自签重装容器变化后图片不丢
      final rel = 'gift_images/$fileName';
      context
          .read<CartProvider>()
          .updateOrderItem(it, giftImage: rel, giftImages: [rel]);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('图片选择失败')),
      );
    }
  }

  // v1.9.97：服务标签对齐真实淘宝——绿色字体、不带框
  Widget _greenTag(String text) {
    return Text(text,
        style: const TextStyle(color: Color(0xFF00A870), fontSize: 10));
  }

  // ============ 价格明细（与商品卡同一栏目） ============
  List<Widget> _priceSectionChildren() {
    // v1.9.96：合并订单（多商品同单号）商品总价/件数按全订单聚合
    final productTotal = _orderItems.fold<double>(0, (s, e) {
      final pt = e.productTotal > 0
          ? e.productTotal
          : e.price + e.shopDiscount + e.platformCoupon;
      return s + pt;
    });
    final totalQty = _orderItems.fold<int>(0, (s, e) => s + e.quantity);
    // 实付款：抓包导入的订单带整单实付总额（单价×数量有分位差），优先用
    final total = _shop.actualTotal > 0 ? _shop.actualTotal : _item.price;
    // 优惠子项（v1.9.93）：抓包/手动编辑的明细优先，空则按总额确定性自动拆分；
    // 有明细时该组总额 = 子项之和（抓包导入的订单 shopDiscount/platformCoupon 为 0）
    final shopSubs = _discountSubs('shop');
    final platformSubs = _discountSubs('platform');
    final paySubs = _discountSubs('pay');
    final shopTotal =
        shopSubs.isNotEmpty ? _subsSum(shopSubs) : _item.shopDiscount;
    final platformTotal =
        platformSubs.isNotEmpty ? _subsSum(platformSubs) : _item.platformCoupon;
    final payTotal = paySubs.isNotEmpty ? _subsSum(paySubs) : _item.payDiscount;
    // 共减 = 店铺优惠 + 平台优惠 + 支付优惠（优先用持久化的共减字段）
    final co = _item.coDiscount > 0
        ? _item.coDiscount
        : (_item.showShopDiscount ? shopTotal : 0) +
            (_item.showPlatformCoupon ? platformTotal : 0) +
            (_item.showPayDiscount ? payTotal : 0);
    return [
      _priceRow('商品总价', '共$totalQty件', '¥${productTotal.toStringAsFixed(2)}'),
      // 运费行：可在编辑菜单开启/修改，默认不显示（金额为 0 也不显示）
      if (_item.showShippingFee)
        _priceRow('运费', '', '¥${_item.shippingFee.toStringAsFixed(2)}',
            valueColor: const Color(0xFF1A1A1A)),
      // 对齐真实淘宝：商品总价与进口税同处一个矩阵、之间无分割线
      if (_item.showTax) _taxRow(),
      // v1.9.85：分割线固定在商品总价（矩阵）下方——不随进口税行隐藏而消失
      const Divider(height: 16, color: Color(0xFFf0f0f0)),
      // 店铺优惠/平台优惠：单击展开子项明细，双击编辑（v1.9.93）；
      // v1.9.94：不再要求金额>0——开关打开就显示（0 值也显示），双击可编辑
      if (_item.showShopDiscount)
        _discountGroupRow(
          group: 'shop',
          icon: 'assets/images/icons/discount_shop.png',
          label: '店铺优惠',
          sub: _item.shopDiscountLabel,
          total: shopTotal,
          subs: shopSubs,
          expanded: _shopDiscountExpanded,
          onToggle: () =>
              setState(() => _shopDiscountExpanded = !_shopDiscountExpanded),
          onEditLabel: () => _pickDiscountLabel('shop'),
        ),
      if (_item.showPlatformCoupon)
        _discountGroupRow(
          group: 'platform',
          icon: 'assets/images/icons/discount_platform.png',
          label: '平台优惠',
          sub: _item.platformCouponLabel,
          total: platformTotal,
          subs: platformSubs,
          expanded: _platformCouponExpanded,
          onToggle: () => setState(
              () => _platformCouponExpanded = !_platformCouponExpanded),
          onEditLabel: () => _pickDiscountLabel('platform'),
        ),
      // v1.9.142：支付优惠（默认不显示，编辑菜单可开），编辑逻辑同店铺/平台优惠
      if (_item.showPayDiscount)
        _discountGroupRow(
          group: 'pay',
          icon: 'assets/images/icons/discount_pay.png',
          label: '支付优惠',
          sub: _item.payDiscountLabel,
          total: payTotal,
          subs: paySubs,
          expanded: _payDiscountExpanded,
          onToggle: () =>
              setState(() => _payDiscountExpanded = !_payDiscountExpanded),
          onEditLabel: () => _pickDiscountLabel('pay'),
        ),
      Row(
        children: [
          const Text('实付款',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: Colors.black)),
          if (co > 0)
            // v1.9.112：共减组与右侧¥金额框同高（上下边缘对齐），高度随金额调整
            Container(
              height: 24,
              margin: const EdgeInsets.only(left: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const Text('共减',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: Color(0xFFF48B54))),
                  Text('¥${_trimZero(co)}',
                      style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFff5000))),
                  const SizedBox(width: 4),
                  // v1.9.110：优惠解析改淡粉色内嵌框（#FEEFEB 无描边）+
                  // 橘→粉渐变文字（ShaderMask），对齐真实淘宝
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEEFEB),
                      borderRadius: BorderRadius.circular(3),
                    ),
                    child: ShaderMask(
                      blendMode: BlendMode.srcIn,
                      shaderCallback: (bounds) => const LinearGradient(
                        colors: [Color(0xFFF07848), Color(0xFFE83870)],
                      ).createShader(bounds),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text('优惠解析',
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: Colors.white)),
                          Icon(Icons.chevron_right,
                              size: 13, color: Colors.white),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const Spacer(),
          // v1.9.112：实付款金额调回真实淘宝大小粗细（比商品卡实付价略大）
          const Text('¥',
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.black)),
          // 实付款：录入多少显示多少（不乘规格数量）
          Text(total.toStringAsFixed(2),
              style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Colors.black)),
        ],
      ),
    ];
  }

  /// 金额去尾零：3.00→3，8.95→8.95，109.80→109.8（对齐真实淘宝共减金额）
  static String _trimZero(num v) {
    final s = v.toStringAsFixed(2);
    if (s.endsWith('.00')) return s.substring(0, s.length - 3);
    if (s.endsWith('0')) return s.substring(0, s.length - 1);
    return s;
  }

  Widget _taxRow() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GestureDetector(
        onDoubleTap: () => _editText('修改进口税内容', _item.taxContent, (v) {
          context.read<CartProvider>().updateOrderItem(_item, taxContent: v);
        }),
        child: Row(
          children: [
            Text('进口税',
                style:
                    AppTextStyles.small.copyWith(fontWeight: FontWeight.bold)),
            const Spacer(),
            Text(_item.taxContent,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: Colors.black)),
          ],
        ),
      ),
    );
  }

  /// 红色小方块图标（对齐真实淘宝价格明细行左侧图标）
  Widget _discountIcon(IconData icon) {
    return Container(
      width: 16,
      height: 16,
      margin: const EdgeInsets.only(right: 5),
      decoration: BoxDecoration(
        color: const Color(0xFFFF2046),
        borderRadius: BorderRadius.circular(3),
      ),
      alignment: Alignment.center,
      child: Icon(icon, color: Colors.white, size: 11),
    );
  }

  /// v1.9.142：优惠分组行图标改高清贴图（店铺/平台/支付三枚区分，
  /// 512px 矢量重绘，小尺寸不虛），尺寸对齐原 16px 红块
  Widget _discountAssetIcon(String asset) {
    return Padding(
      padding: const EdgeInsets.only(right: 5),
      child: Image.asset(asset, width: 16, height: 16),
    );
  }

  Widget _priceRow(String label, String sub, String value,
      {Color? valueColor, IconData? icon}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          if (icon != null) _discountIcon(icon),
          // v1.9.109：价格区标签/数值改黑色粗体（对齐真实淘宝）
          Text(label,
              style: AppTextStyles.small.copyWith(fontWeight: FontWeight.bold)),
          if (sub.isNotEmpty) Text('  $sub', style: AppTextStyles.minSub),
          const Spacer(),
          Text(value,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: valueColor ?? Colors.black)),
        ],
      ),
    );
  }

  // ============ 优惠明细（v1.9.93：可展开 + 双击编辑） ============
  static double _subsSum(List<Map<String, dynamic>> subs) {
    var s = 0.0;
    for (final e in subs) {
      s += (e['amount'] as num?)?.toDouble() ?? 0;
    }
    return double.parse(s.toStringAsFixed(2));
  }

  /// 优惠子项：抓包/手动编辑的 discountDetails JSON 优先，
  /// 没有时按该组总额 + 订单号哈希确定性自动拆分
  List<Map<String, dynamic>> _discountSubs(String group) {
    final raw = _item.discountDetails.trim();
    if (raw.isNotEmpty) {
      try {
        final list = (jsonDecode(raw) as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .where((e) => e['group'] == group)
            .toList();
        if (list.isNotEmpty) return list;
      } catch (_) {}
    }
    return _autoDiscountSubs(group);
  }

  /// 无抓包明细时的确定性自动拆分（对齐真实淘宝常见子项名）
  List<Map<String, dynamic>> _autoDiscountSubs(String group) {
    final total = group == 'shop'
        ? _item.shopDiscount
        : group == 'platform'
            ? _item.platformCoupon
            : _item.payDiscount;
    if (total <= 0) return const [];
    final rnd = Random('${_item.orderNo}_$group'.hashCode);
    double r2(double v) => double.parse(v.toStringAsFixed(2));
    // 支付组：单个子项（支付立减），对齐真实淘宝
    if (group == 'pay') {
      return [
        {'group': group, 'name': '支付立减', 'sub': '', 'amount': r2(total)}
      ];
    }
    if (group == 'shop') {
      if (total >= 40) {
        final a = r2(total * (0.35 + rnd.nextDouble() * 0.1));
        return [
          {'group': group, 'name': '官方立减', 'sub': '', 'amount': a},
          {
            'group': group,
            'name': '单品直降',
            'sub': '立减优惠',
            'amount': r2(total - a)
          },
        ];
      }
      return [
        {'group': group, 'name': '店铺优惠', 'sub': '', 'amount': r2(total)}
      ];
    }
    // 平台组：官方限时补贴/淘金币/红包/消费券
    if (total >= 40) {
      final coin = r2((3 + rnd.nextInt(10)).toDouble());
      final hb = r2((1 + rnd.nextInt(4)).toDouble());
      final subsidy = r2(total - coin - hb);
      if (subsidy > 0) {
        return [
          {'group': group, 'name': '官方限时补贴', 'sub': '秒杀直降', 'amount': subsidy},
          {
            'group': group,
            'name': '淘金币',
            'sub': '已消耗${(coin * 100).round()}',
            'amount': coin
          },
          {'group': group, 'name': '红包', 'sub': '', 'amount': hb},
        ];
      }
    }
    if (total >= 10) {
      final coin = r2((2 + rnd.nextInt(6)).toDouble());
      return [
        {
          'group': group,
          'name': '淘金币',
          'sub': '已消耗${(coin * 100).round()}',
          'amount': coin
        },
        {
          'group': group,
          'name': '消费券',
          'sub': '消费券已抵${r2(total - coin)}元',
          'amount': r2(total - coin)
        },
      ];
    }
    return [
      {
        'group': group,
        'name': '消费券',
        'sub': '消费券已抵${r2(total)}元',
        'amount': r2(total)
      }
    ];
  }

  /// 优惠分组行（店铺优惠/平台优惠/支付优惠）：单击展开/收起子项，双击编辑明细
  Widget _discountGroupRow({
    required String group,
    required String icon,
    required String label,
    required String sub,
    required double total,
    required List<Map<String, dynamic>> subs,
    required bool expanded,
    required VoidCallback onToggle,
    VoidCallback? onEditLabel,
  }) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onToggle,
            onDoubleTap: () => _editDiscountDetails(group, label),
            child: Row(
              children: [
                _discountAssetIcon(icon),
                Text(label, style: AppTextStyles.small),
                // v1.9.110：店铺优惠标签（超级立减/官方立减）改黑色细体无框；
                // v1.9.113：平台优惠标签（满60元可减/淘金币已抵X）改浅橘打底
                // 涂满+深橘字（对齐真实淘宝，此前橘色描边被驳回），双击均可换标签
                if (sub.isNotEmpty)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onDoubleTap: onEditLabel,
                    child: group != 'shop'
                        ? Container(
                            margin: const EdgeInsets.only(left: 6),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 4, vertical: 1),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFDEBDC),
                              borderRadius: BorderRadius.circular(2),
                            ),
                            child: Text(sub,
                                style: const TextStyle(
                                    fontSize: 11, color: Color(0xFFFF5000))),
                          )
                        : Text('  $sub',
                            style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w400,
                                color: Color(0xFF333333))),
                  ),
                const Spacer(),
                Text('-¥${total.toStringAsFixed(2)}',
                    style: const TextStyle(
                        fontSize: 13, color: Color(0xFFff5000))),
                Icon(
                  expanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  size: 16,
                  color: const Color(0xFFff5000),
                ),
              ],
            ),
          ),
        ),
        if (expanded && subs.isEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 21, bottom: 8),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onDoubleTap: () => _editDiscountDetails(group, label),
              child: const Row(
                children: [
                  Text('暂无子项，双击添加',
                      style: TextStyle(fontSize: 12, color: Colors.black26)),
                ],
              ),
            ),
          ),
        if (expanded)
          ...subs.map((s) {
            final name = (s['name'] ?? '').toString();
            final ssub = (s['sub'] ?? '').toString();
            final amount = (s['amount'] as num?)?.toDouble() ?? 0;
            return Padding(
              padding: const EdgeInsets.only(left: 21, bottom: 8),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: () => _editDiscountDetails(group, label),
                child: Row(
                  children: [
                    Text(name,
                        style: AppTextStyles.small
                            .copyWith(color: const Color(0xFF666666))),
                    if (ssub.isNotEmpty)
                      Text('  $ssub', style: AppTextStyles.minSub),
                    const Spacer(),
                    Text('-¥${amount.toStringAsFixed(2)}',
                        style: const TextStyle(
                            fontSize: 13, color: Color(0xFF666666))),
                    const Icon(Icons.chevron_right,
                        size: 14, color: Colors.black26),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  /// 编辑优惠明细（双击店铺优惠/平台优惠栏触发）：
  /// 可增删子项、改名称/副文案/金额；保存后该组总额自动 = 子项之和
  /// 多商品订单修改实付价：先选商品（v1.9.97）
  void _pickItemForPriceEdit(CartProvider provider) {
    showDialog(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('选择要修改的商品', style: TextStyle(fontSize: 15)),
        children: _orderItems
            .map((e) => SimpleDialogOption(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _editNumber('修改实付价（不含运费）', e.price, (v) {
                      provider.updateOrderItem(e, price: v);
                    });
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      '${e.title.length > 12 ? '${e.title.substring(0, 12)}…' : e.title}  ¥${e.price.toStringAsFixed(2)}',
                      style: const TextStyle(fontSize: 13),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ))
            .toList(),
      ),
    );
  }

  /// 优惠标签选择（v1.9.97）：双击店铺优惠/平台优惠/支付优惠右侧橙色标签弹出，
  /// 从常用标签里选，也可自定义或隐藏
  void _pickDiscountLabel(String group) {
    final isShop = group == 'shop';
    final isPay = group == 'pay';
    final presets = isShop
        ? const ['超级立减', '官方立减', '单品直降', '店铺满减', '会员专享价', '店铺券']
        : isPay
            ? const ['支付立减', '银行卡立减', '支付宝立减', '微信立减金', '云闪付立减']
            : const ['满60元可减', '淘金币已抵', '88VIP专享', '跨店满减', '消费券', '红包已抵'];
    final groupName = isShop
        ? '店铺优惠'
        : isPay
            ? '支付优惠'
            : '平台优惠';
    showDialog(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('选择$groupName标签', style: const TextStyle(fontSize: 15)),
        children: [
          ...presets.map((p) => SimpleDialogOption(
                onPressed: () {
                  context.read<CartProvider>().updateOrderItem(
                        _item,
                        shopDiscountLabel: isShop ? p : null,
                        platformCouponLabel: (!isShop && !isPay) ? p : null,
                        payDiscountLabel: isPay ? p : null,
                      );
                  Navigator.pop(ctx);
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(p,
                      style: const TextStyle(
                          fontSize: 13, color: Color(0xFFff5000))),
                ),
              )),
          const Divider(height: 1),
          SimpleDialogOption(
            onPressed: () {
              Navigator.pop(ctx);
              _editText('自定义标签', '', (v) {
                context.read<CartProvider>().updateOrderItem(
                      _item,
                      shopDiscountLabel: isShop ? v : null,
                      platformCouponLabel: (!isShop && !isPay) ? v : null,
                      payDiscountLabel: isPay ? v : null,
                    );
              });
            },
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text('自定义…', style: TextStyle(fontSize: 13)),
            ),
          ),
          SimpleDialogOption(
            onPressed: () {
              context.read<CartProvider>().updateOrderItem(
                    _item,
                    shopDiscountLabel: isShop ? '' : null,
                    platformCouponLabel: (!isShop && !isPay) ? '' : null,
                    payDiscountLabel: isPay ? '' : null,
                  );
              Navigator.pop(ctx);
            },
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text('隐藏标签',
                  style: TextStyle(fontSize: 13, color: Colors.black45)),
            ),
          ),
        ],
      ),
    );
  }

  /// 修改订单编号（v1.9.142）：同单号的所有商品行一起改，
  /// 避免多商品合并订单因单号不一致被拆散
  void _editOrderNo(CartProvider provider) {
    _editText('修改订单编号', _orderNo, (v) {
      final newNo = v.trim();
      final oldNo = _item.orderNo;
      if (newNo.isEmpty || newNo == oldNo) return;
      for (final shop in provider.shops) {
        for (final it in shop.items) {
          if (it.orderNo == oldNo) {
            provider.updateOrderItem(it, orderNo: newNo);
          }
        }
      }
    });
  }

  Future<void> _editDiscountDetails(String group, String label) async {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    // 其他组的明细原样保留
    final others = <Map<String, dynamic>>[];
    final raw = _item.discountDetails.trim();
    if (raw.isNotEmpty) {
      try {
        others.addAll((jsonDecode(raw) as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .where((e) => e['group'] != group));
      } catch (_) {}
    }
    final rows = _discountSubs(group)
        .map((e) => <String, TextEditingController>{
              'name': TextEditingController(text: (e['name'] ?? '').toString()),
              'sub': TextEditingController(text: (e['sub'] ?? '').toString()),
              'amount': TextEditingController(
                  text: ((e['amount'] as num?)?.toDouble() ?? 0)
                      .toStringAsFixed(2)),
            })
        .toList();
    if (rows.isEmpty) {
      rows.add({
        'name': TextEditingController(text: '官方立减'),
        'sub': TextEditingController(),
        'amount': TextEditingController(text: '0.00'),
      });
    }
    final saved = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c2, setState2) => AlertDialog(
          title: Text('编辑$label明细', style: const TextStyle(fontSize: 16)),
          content: SizedBox(
            width: double.maxFinite,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < rows.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: TextField(
                              controller: rows[i]['name'],
                              style: const TextStyle(fontSize: 13),
                              decoration: const InputDecoration(
                                labelText: '名称',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            flex: 3,
                            child: TextField(
                              controller: rows[i]['sub'],
                              style: const TextStyle(fontSize: 13),
                              decoration: const InputDecoration(
                                labelText: '副文案(可空)',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: rows[i]['amount'],
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                      decimal: true),
                              style: const TextStyle(fontSize: 13),
                              decoration: const InputDecoration(
                                labelText: '金额',
                                isDense: true,
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.remove_circle_outline,
                                size: 18, color: Colors.black38),
                            onPressed: () => setState2(() => rows.removeAt(i)),
                          ),
                        ],
                      ),
                    ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => setState2(() => rows.add({
                            'name': TextEditingController(),
                            'sub': TextEditingController(),
                            'amount': TextEditingController(text: '0.00'),
                          })),
                      icon: const Icon(Icons.add, size: 16),
                      label: const Text('添加一项', style: TextStyle(fontSize: 12)),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('取消')),
            TextButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('保存',
                    style: TextStyle(color: Color(0xFFFF5000)))),
          ],
        ),
      ),
    );
    if (saved != true) return;
    final subs = <Map<String, dynamic>>[];
    for (final r in rows) {
      final name = (r['name'] as TextEditingController).text.trim();
      final sub = (r['sub'] as TextEditingController).text.trim();
      final amount =
          double.tryParse((r['amount'] as TextEditingController).text.trim()) ??
              0;
      if (name.isEmpty && amount <= 0) continue;
      subs.add({
        'group': group,
        'name': name.isEmpty ? '优惠' : name,
        'sub': sub,
        'amount': double.parse(amount.abs().toStringAsFixed(2)),
      });
    }
    final merged = [...others, ...subs];
    final sum = _subsSum(subs);
    if (!mounted) return;
    context.read<CartProvider>().updateOrderItem(
          _item,
          discountDetails: jsonEncode(merged),
          shopDiscount: group == 'shop' ? sum : null,
          platformCoupon: group == 'platform' ? sum : null,
          payDiscount: group == 'pay' ? sum : null,
        );
  }

  // ============ 订单信息（对齐 v3.4 image#13） ============
  Widget _buildOrderInfoCard() {
    final provider = context.read<CartProvider>();
    // 按 image#13 顺序：支付方式 -> 天猫积分 -> 微信/支付宝交易号 -> 创建时间 -> 付款时间 -> 发货时间
    final entries = <Widget>[
      _infoRow(
        label: '支付方式',
        value: _item.paymentMethod,
        onTap: () => _showPaymentPicker(provider),
      ),
      if (_item.showTmallPoints)
        _infoRow(
          label: '天猫积分',
          value: '获得${_item.tmallPoints}点积分',
          onTap: () => _editTmallPoints(provider),
        ),
      _infoRow(
        label: _item.paymentMethod.contains('微信') ? '微信交易号' : '支付宝交易号',
        value: _tradeNo,
        onTap: () => _copy(_tradeNo, '交易号已复制'),
        showCopy: true,
      ),
      _infoRow(
        label: '创建时间',
        value: _displayTime(_item.createTime),
        onTap: () => _editDateTime('修改创建时间', _item.createTime, (v) {
          provider.updateOrderItem(_item, createTime: v);
        }),
      ),
      _infoRow(
        label: '付款时间',
        value: _displayTime(_item.payTime),
        onTap: () => _editDateTime('修改付款时间', _item.payTime, (v) {
          provider.updateOrderItem(_item, payTime: v);
        }),
      ),
      // 发货时间：与其他信息行一致的普通行；显示/隐藏控制在右上角 ⋯ 菜单里
      // v1.9.77 起：shipTime 为空（待发货）时自动隐藏该行（对齐真实淘宝）
      if (_item.showShipTime && _item.shipTime.trim().isNotEmpty)
        _infoRow(
          label: '发货时间',
          value: _displayTime(_item.shipTime),
          onTap: () => _editDateTime('修改发货时间', _item.shipTime, (v) {
            provider.updateOrderItem(_item, shipTime: v);
          }),
        ),
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // v1.9.85：恢复折叠——点标题行展开/收起明细（对齐真实淘宝"共N项 ⌄"）
          GestureDetector(
            onTap: () =>
                setState(() => _orderInfoExpanded = !_orderInfoExpanded),
            behavior: HitTestBehavior.opaque,
            child: Row(
              children: [
                const Text('订单信息',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Colors.black87)),
                Text('  共${entries.length}项',
                    style: const TextStyle(
                        fontSize: 12, color: Color(0xFF999999))),
                Icon(
                    _orderInfoExpanded
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    color: const Color(0xFF999999),
                    size: 18),
                const Spacer(),
                GestureDetector(
                  onTap: () => _copy(_orderNo, '订单编号已复制'),
                  child: Row(
                    children: [
                      Text(_orderNo,
                          style: const TextStyle(
                              fontSize: 13, color: Color(0xFF666666))),
                      const SizedBox(width: 4),
                      const Icon(Icons.content_copy,
                          color: Color(0xFF999999), size: 14),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (_orderInfoExpanded) ...[
            const SizedBox(height: 12),
            ...entries,
          ],
        ],
      ),
    );
  }

  /// 生成兜底发货时间：付款/创建时间 + 24 小时，格式与 _fmtTime 输出一致
  String _defaultShipTime() {
    final base = _parseTime(_item.payTime) ??
        _parseTime(_item.createTime) ??
        DateTime.now();
    final t = base.add(const Duration(hours: 24));
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  /// 解析 yyyy-MM-dd HH:mm:ss（兼容 / 分隔），失败返回 null
  DateTime? _parseTime(String raw) {
    final m = RegExp(r'(\d{4})[-/](\d{1,2})[-/](\d{1,2})[ T]'
            r'(\d{1,2}):(\d{1,2})(?::(\d{1,2}))?')
        .firstMatch(raw);
    if (m == null) return null;
    return DateTime(
      int.parse(m.group(1)!),
      int.parse(m.group(2)!),
      int.parse(m.group(3)!),
      int.parse(m.group(4)!),
      int.parse(m.group(5)!),
      int.parse(m.group(6) ?? '0'),
    );
  }

  /// 订单状态：9 个固定选项，改动后自动归入对应栏目
  void _showStatusPicker() {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    DialogHelpers.showOptionPicker(
      context,
      title: '修改订单状态',
      options: CartProvider.orderStatusOptions,
      currentValue: _item.statusTitle,
    ).then((v) {
      if (v != null) {
        context.read<CartProvider>().updateOrderStatus(_shop, _item, v);
      }
    });
  }

  /// 倒计时：滚动式选择器（天+小时+分钟三滚轮，v1.9.151 起支持分钟级快速验证）
  void _editCountdown() {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    DialogHelpers.showCountdownPicker(
      context,
      title: '修改倒计时',
      initial: _item.countDown.isEmpty ? '还剩3天21小时自动确认' : _item.countDown,
    ).then((v) {
      if (v != null && v.isNotEmpty) {
        context.read<CartProvider>().setCountdown(_item, v);
        if (!mounted) return;
        setState(() {
          _countdownDisplay = v;
        });
        _startCountdownTimer();
      }
    });
  }

  /// 时间统一显示 yyyy-MM-dd HH:mm:ss 原始格式
  String _displayTime(String raw) {
    return raw;
  }

  Widget _infoRow({
    required String label,
    required String value,
    required VoidCallback onTap,
    bool showCopy = false,
  }) {
    return GestureDetector(
      onDoubleTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          children: [
            Text(label, style: AppTextStyles.smallSub),
            const SizedBox(width: 12),
            Expanded(
              child: Text(value,
                  style: AppTextStyles.small,
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
            ),
            if (showCopy) ...[
              const SizedBox(width: 4),
              GestureDetector(
                onTap: () => _copy(value, '$label已复制'),
                child: const Icon(Icons.content_copy,
                    color: Color(0xFF999999), size: 14),
              ),
            ],
            const Icon(Icons.chevron_right, color: Color(0xFFcccccc), size: 16),
          ],
        ),
      ),
    );
  }

  // ============ 订单保障（v1.9.154：胶囊固定宽度可横滑，屏内 2 个+露出半个，跟标签走） ============
  Widget _buildGuaranteeCard() {
    final pills = _guaranteePills();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text('订单保障',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Colors.black87)),
              const Spacer(),
              Text(_snapshotText(), style: AppTextStyles.minSub),
              const Icon(Icons.chevron_right,
                  color: Color(0xFFcccccc), size: 16),
            ],
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              // v1.9.155：≤2 个胶囊时均分占满一行（真淘宝 2 胶囊就是撑满的）；
              // ≥3 个时固定宽度横滑，屏内 2 个完整 + 第 3 个露出半个
              if (pills.length <= 2) {
                return Row(
                  children: [
                    for (var i = 0; i < pills.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(child: pills[i]),
                    ],
                  ],
                );
              }
              final pillW = (constraints.maxWidth - 8) / 2.5;
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (var i = 0; i < pills.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      SizedBox(width: pillW, child: pills[i]),
                    ],
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  /// 凭据文案：当天下单显示「今日下单」，否则「M月d日下单」
  String _snapshotText() {
    final base = _parseTime(_item.createTime) ?? _parseTime(_item.payTime);
    if (base == null) return '凭据：今日下单交易快照';
    final now = DateTime.now();
    final sameDay =
        base.year == now.year && base.month == now.month && base.day == now.day;
    return sameDay ? '凭据：今日下单交易快照' : '凭据：${base.month}月${base.day}日下单交易快照';
  }

  /// 保障胶囊列表：默认 88VIP 退货包运费永远在最前（v1.9.155 用户明确），
  /// 之后按订单服务标签（抓包 detailTags）追加——
  /// 大促价保 → 退货宝 → 极速退款 → 7天无理由退货 → 海外直邮 → 正品保障；
  /// 「不支持7天无理由」不出 7天无理由胶囊；一个标签都不沾 → 补退货宝凑默认 2 个。
  List<Widget> _guaranteePills() {
    // 只用真实标签（detailTags / returnText），不吃 displayTags 的兜底默认标签
    final tags = _item.detailTags.isNotEmpty
        ? List<String>.from(_item.detailTags)
        : (_item.returnText.trim().isNotEmpty
            ? [_item.returnText.trim()]
            : <String>[]);
    bool hasAny(List<String> keys) =>
        tags.any((t) => keys.any((k) => t.contains(k)));
    final out = <Widget>[];

    // 1) 默认 88VIP 退货包运费永远在最前
    out.add(_guaranteePill(
      title: '退货包运费',
      subtitle: '上门取件可用',
      subtitleColor: const Color(0xFF999999),
      badge: '88VIP',
    ));

    // 2) 价保（大促价保/15天价保/30天价保）→ 申请价保 + 截止时间
    final priceTag = tags.firstWhere((t) => t.contains('价保'), orElse: () => '');
    if (priceTag.isNotEmpty) {
      final days = priceTag.contains('30')
          ? 30
          : priceTag.contains('15')
              ? 15
              : 7; // 大促价保默认付款时间 +7 天
      out.add(_guaranteePill(
        title: '大促价保',
        trailing: '申请价保',
        subtitle: _priceProtectDeadline(days),
        subtitleColor: const Color(0xFFff5000),
      ));
    }

    // 3) 退货宝
    if (hasAny(const ['退货宝'])) {
      out.add(_guaranteePill(
        title: '退货宝',
        subtitle: '服务已生效',
        subtitleColor: const Color(0xFFff5000),
      ));
    }

    // 4) 极速退款
    if (hasAny(const ['极速退款'])) {
      out.add(_guaranteePill(
        title: '极速退款',
        subtitle: '满足条件享极速退款',
        subtitleColor: const Color(0xFF999999),
      ));
    }

    // 5) 7天无理由退货（「不支持7天无理由」不算）
    if (tags.any((t) => t.contains('7天无理由') && !t.contains('不支持'))) {
      out.add(_guaranteePill(
        title: '7天无理由退货',
        subtitle: '物流签收后7天内可享',
        subtitleColor: const Color(0xFF999999),
      ));
    }

    // 6) 海外直邮（无副标题）
    if (hasAny(const ['海外直邮'])) {
      out.add(_guaranteePill(
        title: '海外直邮',
        subtitle: '',
      ));
    }

    // 7) 正品保障（假一赔四/假一赔十）
    if (hasAny(const ['假一赔', '正品保障'])) {
      out.add(_guaranteePill(
        title: '正品保障',
        subtitle: '100%正品假一赔十',
        subtitleColor: const Color(0xFF999999),
      ));
    }

    // 一个标签胶囊都没出 → 补退货宝凑默认 2 个（88VIP退货包运费已在最前）
    if (out.length == 1) {
      out.add(_guaranteePill(
        title: '退货宝',
        subtitle: '服务已生效',
        subtitleColor: const Color(0xFFff5000),
      ));
    }
    return out;
  }

  /// 价保截止时间：付款时间（无则创建时间）+ N 天，格式「至M/d 23:59」
  String _priceProtectDeadline(int days) {
    final base = _parseTime(_item.payTime) ??
        _parseTime(_item.createTime) ??
        DateTime.now();
    final end = base.add(Duration(days: days));
    return '至${end.month}/${end.day} 23:59';
  }

  /// 保障小胶囊（88VIP 角标 + 标题 + ›，下方一行小字说明）
  /// v1.9.155：整体放大对齐真淘宝（内边距/字号加大，框架更高）
  Widget _guaranteePill({
    required String title,
    required String subtitle,
    Color subtitleColor = const Color(0xFF999999),
    String? badge,
    String? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F8FA),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              if (badge != null) ...[
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 3, vertical: 1),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1A1A1A),
                    borderRadius: BorderRadius.circular(2),
                  ),
                  child: Text(badge,
                      style: const TextStyle(
                          color: Color(0xFFFFD89E),
                          fontSize: 9,
                          fontWeight: FontWeight.bold)),
                ),
                const SizedBox(width: 4),
              ],
              Flexible(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF1A1A1A))),
              ),
              if (trailing != null)
                Flexible(
                  child: Text(trailing,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFff5000))),
                ),
              const Icon(Icons.chevron_right,
                  color: Color(0xFF999999), size: 14),
            ],
          ),
          const SizedBox(height: 3),
          Text(subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: subtitleColor)),
        ],
      ),
    );
  }

  // ============ 商品推荐（2 列瀑布流，素材池随机 6-8 个，双击图片可替换） ============
  List<SearchResultItem>? _recPicks;
  String? _recSig;

  Widget _buildRecommendCard() {
    // 素材池随机抽取（图+名对应）；素材变化时重抽；池空时回退内置数据
    final pool = context.watch<MaterialPoolProvider>();
    final sig =
        '${pool.entries.length}/${pool.entries.where((e) => e.title.isNotEmpty).length}';
    if (!pool.loading && (_recPicks == null || _recSig != sig)) {
      _recSig = sig;
      _recPicks = pool.recommendGoods(6 + Random().nextInt(3));
    }
    final picks = _recPicks ??
        (([...MockData.guessLikeGoods]..shuffle(Random())).take(6).toList());
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      color: Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('看了又看 · 为你推荐',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: Colors.black87)),
          const SizedBox(height: 12),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 0.68,
            ),
            itemCount: picks.length,
            itemBuilder: (_, i) => _recommendGridCard(picks[i]),
          ),
        ],
      ),
    );
  }

  Widget _recommendGridCard(SearchResultItem g) {
    // 图片支持自定义替换（以商品标题为 key，全局同步，无"自定义"角标）
    final override = context.watch<ProductImageProvider>().imageFor(g.title);
    final imageUrl = override ?? g.imageUrl;
    return GestureDetector(
      onDoubleTap: () {
        if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
        pickProductImageFromGallery(context, g.title);
      },
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFFFAFAFA),
          borderRadius: BorderRadius.circular(6),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: AppImage(url: imageUrl, fit: BoxFit.cover),
            ),
            Padding(
              padding: const EdgeInsets.all(6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(g.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 11, height: 1.3, color: Color(0xFF1A1A1A))),
                  const SizedBox(height: 4),
                  Text('¥${g.price}',
                      style: const TextStyle(
                          color: Color(0xFFff5000),
                          fontSize: 13,
                          fontWeight: FontWeight.bold)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============ 底部栏（v1.9.85 按状态照搬真实淘宝截图，图标用贴图） ============
  // 待发货（多数）：客服/投诉 + 催发货（橙）
  // 待发货（少数）：客服/投诉 + 申请开票 + 催发货 + 修改地址（橙）
  // 已发货/运输中/待确认收货：客服/更多 + 延长收货 + 查看物流 + 确认收货（橙）
  // 交易成功/待评价：客服/更多 + 追加评价 + 查看物流 + 再买一单（橙）
  // 退款/售后：客服/更多 + 加入购物车 + 钱款去向 + 联系商家（橙）
  Widget _buildBottomBar() {
    final category = CartProvider.statusCategory(
        _item.statusTitle.isEmpty ? _shop.orderSubStatus : _item.statusTitle);
    final isSignedPending = category == '待收货';
    final isTradeSuccess = _isWaitRate || category == '已完成';
    final isRefund = category == '退款/售后';
    // 待发货两种框架：多数=仅催发货；约 1/4（按订单号哈希）=申请开票+催发货+修改地址
    final pendingShipFull =
        _orderNo.isNotEmpty && _orderNo.hashCode.abs() % 4 == 0;
    // 左侧图标位：待发货=客服+投诉，其余=客服+更多
    final secondIsMore = !_isPendingShip;
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Color(0xFFF0F0F0))),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            children: [
              _bottomAction('assets/images/icons/order_kefu.png', '客服',
                  onTap: _gotoServiceChat),
              _bottomAction(
                  secondIsMore
                      ? 'assets/images/icons/order_gengduo.png'
                      : 'assets/images/icons/order_tousu.png',
                  secondIsMore ? '更多' : '投诉',
                  // v1.9.139：「更多」恢复与客服同大（22px/10号，对齐真实淘宝）
                  onTap: secondIsMore ? _showMoreSheet : _gotoComplaint),
              const Spacer(),
              if (_isPendingShip) ...[
                // v1.9.134：对齐真实淘宝——催发货=白底灰框黑字，修改地址=橙底白字（常驻）
                if (pendingShipFull) ...[
                  _outlineBtn('申请开票', onTap: () => _demoToast('申请开票')),
                  const SizedBox(width: 8),
                ],
                _frameBtn('催发货', onTap: _urgeShip),
                const SizedBox(width: 8),
                _primaryBtn('修改地址',
                    color: const Color(0xFFff5000), onTap: _editAddress),
              ] else if (isTradeSuccess) ...[
                _outlineBtn('追加评价', onTap: () {
                  if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => RateOrderScreen(shop: _shop, item: _item),
                    ),
                  );
                }),
                const SizedBox(width: 8),
                _outlineBtn('查看物流', onTap: _gotoLogistics),
                const SizedBox(width: 8),
                _primaryBtn('再买一单',
                    color: const Color(0xFFff5000),
                    onTap: () => _reAddToCart(_item)),
              ] else if (isSignedPending) ...[
                // v1.9.135：左一按钮三状态随机分配（按订单号哈希稳定随机）——
                // 催物流 / 延长收货 / 催促配送，字体样式与框架底色完全一致（_outlineBtn 灰底）
                () {
                  const firstBtnPool = ['催物流', '延长收货', '催促配送'];
                  final firstBtn = firstBtnPool[
                      _orderNo.isEmpty ? 1 : _orderNo.hashCode.abs() % 3];
                  return _outlineBtn(firstBtn, onTap: () {
                    switch (firstBtn) {
                      case '催物流':
                        _demoToast('已催促物流加急配送');
                        break;
                      case '催促配送':
                        _demoToast('已催促配送员尽快送达');
                        break;
                      default:
                        _demoToast('已延长收货时间');
                    }
                  });
                }(),
                const SizedBox(width: 8),
                _outlineBtn('查看物流', onTap: _gotoLogistics),
                const SizedBox(width: 8),
                _primaryBtn('确认收货', color: const Color(0xFFff5000), onTap: () {
                  if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
                  context.read<CartProvider>().markSigned(_shop, _item);
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('已确认收货'),
                    duration: Duration(seconds: 1),
                  ));
                }),
              ] else if (isRefund) ...[
                _outlineBtn('加入购物车', onTap: () => _reAddToCart(_item)),
                const SizedBox(width: 8),
                _outlineBtn('钱款去向', onTap: () => _gotoRefund(_item)),
                const SizedBox(width: 8),
                _primaryBtn('联系商家',
                    color: const Color(0xFFff5000), onTap: _gotoServiceChat),
              ] else if (category == '待付款') ...[
                // v1.9.86：待付款对齐真实淘宝——取消订单 + 立即付款
                _outlineBtn('取消订单', onTap: () => _demoToast('取消订单')),
                const SizedBox(width: 8),
                _primaryBtn('立即付款',
                    color: const Color(0xFFff5000),
                    onTap: () => _demoToast('立即付款')),
              ] else
                _primaryBtn('查看详情',
                    color: const Color(0xFFff5000), onTap: () {}),
            ],
          ),
        ),
      ),
    );
  }

  /// 「催发货」提醒
  void _urgeShip() {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('已提醒商家尽快发货'),
      duration: Duration(seconds: 1),
    ));
  }

  /// 平台功能类按钮：演示样式仅提示
  void _demoToast(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      duration: const Duration(seconds: 1),
    ));
  }

  /// 底部「客服」→ 旺旺聊天页（照搬真实淘宝店铺客服会话）
  void _gotoServiceChat() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          conversation: Conversation(
            avatar: '',
            title: _shop.shopName,
            description: '店铺客服在线',
            createAt: '',
          ),
          accentColor: const Color(0xFFFF5000),
        ),
      ),
    );
  }

  /// 底部「投诉」→ 投诉商家页
  void _gotoComplaint() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ComplaintScreen(shop: _shop, item: _item),
      ),
    );
  }

  /// v1.9.164：锁定态 ⋯ → 快捷入口面板（纯浏览，与订单列表三个点同一套）
  void _openShortcutsSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const ShortcutsSheet(),
    );
  }

  /// 底部「更多」→ 更多操作小弹窗（v1.9.164 对齐真实淘宝截图：
  /// 锚定在底栏上方左侧的小白卡，非全宽底部弹层）
  void _showMoreSheet() {
    showDialog(
      context: context,
      barrierColor: Colors.transparent,
      barrierDismissible: true,
      builder: (ctx) => Align(
        alignment: Alignment.bottomLeft,
        child: Padding(
          padding: const EdgeInsets.only(left: 10, bottom: 68),
          child: Material(
            color: Colors.white,
            borderRadius: BorderRadius.circular(10),
            elevation: 10,
            shadowColor: Colors.black26,
            child: Container(
              width: 124,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _popupItem(ctx, '延长收货', () {
                    if (AppLock.blocked(context)) return; // 修改类，锁定拦截
                    _demoToast('已延长收货时间');
                  }),
                  const Divider(
                      height: 0.5, thickness: 0.5, color: Color(0xFFF0F0F0)),
                  _popupItem(ctx, '加入购物车', () {
                    Navigator.of(ctx).pop();
                    _reAddToCart(_item); // 内部已带锁定拦截
                  }),
                  const Divider(
                      height: 0.5, thickness: 0.5, color: Color(0xFFF0F0F0)),
                  _popupItem(ctx, '申请开票', () => _demoToast('申请开票')),
                  const Divider(
                      height: 0.5, thickness: 0.5, color: Color(0xFFF0F0F0)),
                  _popupItem(ctx, '投诉', () {
                    Navigator.of(ctx).pop();
                    _gotoComplaint();
                  }),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 更多弹窗单行项（高度约 42、文字居中）
  Widget _popupItem(BuildContext ctx, String text, VoidCallback onTap) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: 42,
        alignment: Alignment.center,
        child: Text(text,
            style: const TextStyle(fontSize: 14, color: Color(0xFF333333))),
      ),
    );
  }

  void _gotoLogistics() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => LogisticsScreen(item: _item, shopName: _shop.shopName),
      ),
    );
  }

  /// 修改地址（底部按钮与地址区双击共用）
  void _editAddress() {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    final provider = context.read<CartProvider>();
    _editText('修改地址（第一行收件人，第二行起地址）', '${_item.receiver}\n${_item.address}',
        (v) {
      final lines = v
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();
      if (lines.isNotEmpty) {
        provider.updateOrderItem(_item, receiver: lines.first);
      }
      if (lines.length > 1) {
        provider.updateOrderItem(_item, address: lines.sublist(1).join('\n'));
      }
    }, maxLines: 3);
  }

  /// 底栏图标位（v1.9.85：用高清贴图，对齐真实淘宝截图）
  Widget _bottomAction(String asset, String label,
      {VoidCallback? onTap, bool big = false}) {
    // v1.9.139：所有图标位统一 22px/10px（更多不再加大，big 参数保留备用）
    final double iconSize = big ? 36 : 22;
    final double fontSize = big ? 14 : 10;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: const EdgeInsets.only(right: 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset(asset, width: iconSize, height: iconSize),
            const SizedBox(height: 2),
            Text(label,
                style: TextStyle(
                    color: const Color(0xFF666666), fontSize: fontSize)),
          ],
        ),
      ),
    );
  }

  // 底部次按钮：灰底圆角矩形（对齐真实淘宝切图：#F2F2F4 底、圆角约 10、字号 13）
  Widget _outlineBtn(String text, {VoidCallback? onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        constraints: const BoxConstraints(minWidth: 72, minHeight: 30),
        decoration: BoxDecoration(
          color: const Color(0xFFF2F2F4),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Center(
          child: Text(text,
              style: const TextStyle(color: Color(0xFF333333), fontSize: 13)),
        ),
      ),
    );
  }

  // v1.9.97：橙色带框按钮（更换款式，对齐真实淘宝：白底+橙框+橙字）
  Widget _orangeOutlineBtn(String text, {VoidCallback? onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        constraints: const BoxConstraints(minWidth: 72, minHeight: 30),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: const Color(0xFFff5000)),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Center(
          child: Text(text,
              style: const TextStyle(color: Color(0xFFff5000), fontSize: 13)),
        ),
      ),
    );
  }

  // 底部灰框按钮：白底+灰框+黑字（v1.9.134 催发货，对齐真实淘宝）
  Widget _frameBtn(String text, {VoidCallback? onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
        constraints: const BoxConstraints(minWidth: 80, minHeight: 32),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: const Color(0xFFDDDDDD)),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Center(
          child: Text(text,
              style: const TextStyle(
                  color: Color(0xFF1A1A1A),
                  fontSize: 14,
                  fontWeight: FontWeight.w500)),
        ),
      ),
    );
  }

  // 底部主按钮：橙底白字圆角矩形（对齐真实淘宝切图）
  Widget _primaryBtn(String text, {required Color color, VoidCallback? onTap}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 7),
        constraints: const BoxConstraints(minWidth: 80, minHeight: 32),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Center(
          child: Text(text,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w600)),
        ),
      ),
    );
  }

  // ============ 编辑弹窗 ============
  /// 地址展开区的一行（标签灰 + 内容黑）
  Widget _addrInfoRow(String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 60,
          child: Text(label,
              style: const TextStyle(fontSize: 12, color: Color(0xFF999999))),
        ),
        Expanded(
          child: Text(value,
              style: const TextStyle(fontSize: 12, color: Color(0xFF333333))),
        ),
      ],
    );
  }

  /// 收件人手机号脱敏显示（v1.9.152）：
  /// 空 → 默认「86-186****5652」；有值 → 取后 11 位，显示 86-前3位****后4位
  String _maskPhone() {
    final p = _item.phone;
    if (p.isEmpty) return '86-186****5652';
    final digits = p.replaceAll(RegExp(r'[^0-9]'), '');
    final last11 = digits.length >= 11
        ? digits.substring(digits.length - 11)
        : digits;
    if (last11.length >= 7) {
      return '86-${last11.substring(0, 3)}****${last11.substring(last11.length - 4)}';
    }
    return p;
  }

  void _editText(String title, String initial, ValueChanged<String> onSave,
      {int maxLines = 1}) {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    DialogHelpers.showTextInput(context,
            title: title, initial: initial, maxLines: maxLines)
        .then((v) {
      if (v != null && v.isNotEmpty) onSave(v);
    });
  }

  void _editDateTime(
      String title, String initial, ValueChanged<String> onSave) {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    DialogHelpers.showDateTimePicker(context, title: title, initial: initial)
        .then((v) {
      if (v != null && v.isNotEmpty) onSave(v);
    });
  }

  void _showOptionPicker({
    required String title,
    required List<String> options,
    required String currentValue,
    required ValueChanged<String> onSave,
  }) {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    DialogHelpers.showOptionPicker(
      context,
      title: title,
      options: options,
      currentValue: currentValue,
    ).then((v) {
      if (v != null) onSave(v);
    });
  }

  void _copy(String text, String tip) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tip), duration: const Duration(seconds: 1)));
  }

  // ============ 支付方式（image#10 二选一） ============
  void _showPaymentPicker(CartProvider provider) {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    const options = ['支付宝支付', '微信支付'];
    DialogHelpers.showOptionPicker(
      context,
      title: '修改支付方式',
      options: options,
      currentValue: _item.paymentMethod,
    ).then((v) {
      if (v == null) return;
      provider.updateOrderItem(_item, paymentMethod: v);
    });
  }

  // ============ 天猫积分编辑 ============
  void _editTmallPoints(CartProvider provider) {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx2, setState) {
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('天猫积分',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Text('显示', style: TextStyle(fontSize: 14)),
                      Switch(
                        value: _item.showTmallPoints,
                        onChanged: (v) => setState(() {
                          provider.updateOrderItem(_item, showTmallPoints: v);
                        }),
                        activeColor: const Color(0xFFff5000),
                      ),
                    ],
                  ),
                  TextField(
                    keyboardType: TextInputType.number,
                    controller: TextEditingController(
                        text: _item.tmallPoints.toString()),
                    decoration: const InputDecoration(
                      labelText: '积分数量',
                      hintText: '请输入积分',
                    ),
                    onSubmitted: (s) {
                      final n = int.tryParse(s) ?? _item.tmallPoints;
                      provider.updateOrderItem(_item, tmallPoints: n);
                    },
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFff5000)),
                    child: const Text('确定'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ============ 编辑标签（订单保障） ============
  void _editTags() {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    final allTags = [
      '极速退款',
      '7天无理由',
      '退货宝',
      '海外直邮',
      '大促价保',
      '假一赔四',
      '破损包退',
      '15天价保',
      '15天退货',
      '88VIP 退货运费险',
      '88VIP 极速退款',
      '88VIP 7天无理由',
    ];
    final provider = context.read<CartProvider>();
    final selected = Set<String>.from(_item.detailTags);
    DialogHelpers.showMultiOptionPicker(
      context,
      title: '编辑标签（显示/隐藏）',
      options: allTags,
      initiallySelected: selected,
    ).then((result) {
      if (result == null) return;
      provider.updateOrderItem(
        _item,
        detailTags: result.toList()
          ..sort((a, b) {
            final ia = allTags.indexOf(a);
            final ib = allTags.indexOf(b);
            return ia.compareTo(ib);
          }),
      );
    });
  }

  // ============ 右上角编辑菜单 ============
  /// v1.9.127：右上角 ⋯ 单击 → 操作菜单（编辑订单/克隆订单）
  void _showMoreActions() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined, size: 22),
              title: const Text('编辑订单', style: TextStyle(fontSize: 14)),
              onTap: () {
                Navigator.of(ctx).pop();
                _showEditMenu();
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy_outlined, size: 22),
              title: const Text('克隆订单', style: TextStyle(fontSize: 14)),
              subtitle: const Text('复制本单并生成新订单号，可再修改单号/时间等',
                  style: TextStyle(fontSize: 12, color: Color(0xFF999999))),
              onTap: () {
                Navigator.of(ctx).pop();
                _cloneOrder();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// v1.9.127：克隆本单（整店卡片深拷贝+新订单号），跳到克隆单详情页继续编辑
  void _cloneOrder() {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    final provider = context.read<CartProvider>();
    final cloned = provider.cloneShop(_shop);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('已克隆订单（已生成新订单号），点信息行可改单号/时间'),
        duration: Duration(seconds: 2),
      ),
    );
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            OrderDetailScreen(shop: cloned, item: cloned.items.first),
      ),
    );
  }

  void _showEditMenu() {
    final provider = context.read<CartProvider>();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx2, setSheetState) {
          return Container(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(context).size.height * 0.85,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: const BoxDecoration(
                    border:
                        Border(bottom: BorderSide(color: Color(0xFFf0f0f0))),
                  ),
                  child: Row(
                    children: [
                      const Text('订单编辑',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.bold)),
                      const Spacer(),
                      GestureDetector(
                        onTap: () => Navigator.of(ctx).pop(),
                        child:
                            const Icon(Icons.close, color: Color(0xFF999999)),
                      ),
                    ],
                  ),
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      _editTile(Icons.label_outline, '编辑标签（显示/隐藏）', () {
                        _editTags();
                      }),
                      _editTile(Icons.edit_note, '修改 7天无理由 文字', () {
                        _editText('修改 7天无理由 文字', _item.returnText, (v) {
                          provider.updateOrderItem(_item, returnText: v);
                        });
                      }),
                      _editTile(Icons.title, '修改状态标题', () {
                        _showStatusPicker();
                      }),
                      // 倒计时只在待收货类状态可见，其它状态下修改无效（不显示该入口）
                      if (CartProvider.statusCategory(_item.statusTitle) ==
                          '待收货')
                        _editTile(Icons.timelapse, '修改倒计时', () {
                          _editCountdown();
                        }),
                      _editTile(Icons.local_shipping, '修改物流状态', () {
                        _showOptionPicker(
                          title: '修改物流状态',
                          options: [
                            '已揽件 · 预计后天送达',
                            '运输中 · 预计明天送达',
                            '派送中 · 快递员正在派送',
                            '已签收 · 包裹已到达',
                            '已到达代收点',
                            '物流异常 · 请联系快递员',
                          ],
                          currentValue: _item.logistics,
                          onSave: (v) =>
                              provider.updateOrderItem(_item, logistics: v),
                        );
                      }),
                      const Divider(height: 1),
                      _editTile(Icons.location_on, '修改地址', () {
                        _editText('修改地址', _item.address, (v) {
                          provider.updateOrderItem(_item, address: v);
                        });
                      }),
                      _editTile(Icons.person, '修改收件人', () {
                        _editText('修改收件人', _item.receiver, (v) {
                          provider.updateOrderItem(_item, receiver: v);
                        });
                      }),
                      _editTile(Icons.phone, '修改手机号', () {
                        // v1.9.152：手机号原本硬编码 86-186****5652 无法改，
                        // 现新增 phone 字段，录入完整号码后详情页脱敏显示
                        _editText('修改手机号（完整号码）',
                            _item.phone.isEmpty ? '186****5652' : _item.phone,
                            (v) {
                          provider.updateOrderItem(_item, phone: v);
                        });
                      }),
                      _editTile(Icons.access_time, '修改送达文字', () {
                        _editText('修改送达文字', _item.deliveryText, (v) {
                          provider.updateOrderItem(_item, deliveryText: v);
                        });
                      }),
                      _switchTile(Icons.visibility_off, '隐藏"发货时间"行',
                          value: !_item.showShipTime, onChanged: (v) {
                        // 重新显示时若时间为空，自动按付款/创建时间 +24h 兜底
                        if (!v && _item.shipTime.trim().isEmpty) {
                          provider.updateOrderItem(_item,
                              showShipTime: true, shipTime: _defaultShipTime());
                        } else {
                          provider.updateOrderItem(_item, showShipTime: !v);
                        }
                        setSheetState(() {});
                      }),
                      _switchTile(Icons.visibility_off, '隐藏"承诺发货"行',
                          value: !_item.showDeliveryPromise, onChanged: (v) {
                        provider.updateOrderItem(_item,
                            showDeliveryPromise: !v);
                        setSheetState(() {});
                      }),
                      _switchTile(Icons.visibility_off, '隐藏"准时送达"行',
                          value: !_item.showOnTime, onChanged: (v) {
                        provider.updateOrderItem(_item, showOnTime: !v);
                        setSheetState(() {});
                      }),
                      _editTile(Icons.view_agenda_outlined, '准时送达卡片样式', () {
                        const options = [
                          '随机',
                          '单排 · 预计送达',
                          '双排 · 承诺+送货上门',
                        ];
                        DialogHelpers.showOptionPicker(
                          context,
                          title: '准时送达卡片样式',
                          options: options,
                          currentValue: options[_item.onTimeStyle + 1],
                        ).then((v) {
                          if (v == null) return;
                          provider.updateOrderItem(_item,
                              onTimeStyle: options.indexOf(v) - 1);
                        });
                      }),
                      // v1.9.80：「平台加补后/领券后」价格行已从列表卡片删除，
                      // 对应的两个隐藏开关无效，移除避免误导
                      _switchTile(Icons.visibility_off, '隐藏"进口税"行',
                          value: !_item.showTaxInfoLine, onChanged: (v) {
                        provider.updateOrderItem(_item, showTaxInfoLine: !v);
                        setSheetState(() {});
                      }),
                      _editTile(Icons.check_circle, '标记为已签收', () {
                        provider.markSigned(_shop, _item);
                        Navigator.of(ctx).pop();
                      }),
                      const Divider(height: 1),
                      _editTile(Icons.store, '修改店铺名', () {
                        _editText('修改店铺名', _shop.shopName, (v) {
                          provider.updateShop(_shop, shopName: v);
                        });
                      }),
                      _editTile(Icons.short_text, '店铺信息行样式', () {
                        _pickShopLineStyle();
                      }),
                      _editTile(Icons.thumb_up, '修改好评率', () {
                        _editText('修改好评率', _shop.goodRate, (v) {
                          provider.updateShop(_shop, goodRate: v);
                        });
                      }),
                      _editTile(Icons.sentiment_satisfied, '修改客服满意度', () {
                        _editText('修改客服满意度', _shop.csRate, (v) {
                          provider.updateShop(_shop, csRate: v);
                        });
                      }),
                      _editTile(Icons.people, '修改粉丝数', () {
                        _editText('修改粉丝数', _shop.fansCount, (v) {
                          provider.updateShop(_shop, fansCount: v);
                        });
                      }),
                      const Divider(height: 1),
                      _editTile(Icons.payment, '修改支付方式', () {
                        _showPaymentPicker(provider);
                      }),
                      _editTile(Icons.account_balance_wallet, '修改交易号', () {
                        _editText('修改交易号', _tradeNo, (v) {
                          if (_item.paymentMethod.contains('微信')) {
                            provider.updateOrderItem(_item, wechatTradeNo: v);
                          } else {
                            provider.updateOrderItem(_item, alipayTradeNo: v);
                          }
                        });
                      }),
                      // v1.9.142：订单编号可改——同单号的所有商品行联动改，
                      // 避免多商品合并订单分组被打散
                      _editTile(Icons.tag, '修改订单编号', () {
                        _editOrderNo(provider);
                      }),
                      const Divider(height: 1),
                      _editTile(Icons.monetization_on, '修改商品总价', () {
                        _editNumber('修改商品总价', _item.productTotal, (v) {
                          provider.updateOrderItem(_item, productTotal: v);
                        });
                      }),
                      // v1.9.96：实付价（商品卡单价行）与实付款（订单总额）分开编辑
                      // v1.9.97：多商品订单先选要改哪个商品（也可直接双击商品卡上的金额）
                      _editTile(Icons.price_check, '修改实付价', () {
                        if (_orderItems.length > 1) {
                          _pickItemForPriceEdit(provider);
                        } else {
                          _editNumber('修改实付价（不含运费）', _item.price, (v) {
                            // 直接写入实付价，provider 不会再用组成项重算覆盖
                            provider.updateOrderItem(_item, price: v);
                          });
                        }
                      }),
                      _editTile(Icons.payments, '修改实付款', () {
                        _editNumber(
                            '修改实付款（整单总额，含运费）',
                            _shop.actualTotal > 0
                                ? _shop.actualTotal
                                : _item.price, (v) {
                          // 实付款是订单级字段，直接写店铺 actualTotal；
                          // 之后若再改实付价/优惠等组成项，会按组成项重算覆盖
                          provider.updateShop(_shop, actualTotal: v);
                        });
                      }),
                      // v1.9.98：更换款式按钮默认隐藏，需要时从这里打开
                      _switchTile(Icons.swap_horiz, '显示更换款式',
                          value: _item.showStyleBtn, onChanged: (v) {
                        provider.updateOrderItem(_item, showStyleBtn: v);
                        setSheetState(() {});
                      }),
                      _switchTile(Icons.local_shipping_outlined, '显示运费行',
                          value: _item.showShippingFee, onChanged: (v) {
                        provider.updateOrderItem(_item, showShippingFee: v);
                        setSheetState(() {});
                      }),
                      _editTile(Icons.local_shipping, '修改运费', () {
                        _editNumber('修改运费', _item.shippingFee, (v) {
                          provider.updateOrderItem(_item, shippingFee: v);
                        });
                      }),
                      _switchTile(Icons.visibility_off, '隐藏店铺优惠',
                          value: !_item.showShopDiscount, onChanged: (v) {
                        provider.updateOrderItem(_item, showShopDiscount: !v);
                        setSheetState(() {});
                      }),
                      _editTile(Icons.money_off, '修改店铺优惠', () {
                        _editNumber('修改店铺优惠', _item.shopDiscount, (v) {
                          provider.updateOrderItem(_item, shopDiscount: v);
                        });
                      }),
                      _switchTile(Icons.visibility_off, '隐藏平台优惠',
                          value: !_item.showPlatformCoupon, onChanged: (v) {
                        provider.updateOrderItem(_item, showPlatformCoupon: !v);
                        setSheetState(() {});
                      }),
                      _editTile(Icons.local_offer, '修改平台优惠', () {
                        _editNumber('修改平台优惠', _item.platformCoupon, (v) {
                          provider.updateOrderItem(_item, platformCoupon: v);
                        });
                      }),
                      // v1.9.142：支付优惠（默认不显示，开关打开后出现）
                      _switchTile(Icons.visibility_off, '隐藏支付优惠',
                          value: !_item.showPayDiscount, onChanged: (v) {
                        provider.updateOrderItem(_item, showPayDiscount: !v);
                        setSheetState(() {});
                      }),
                      _editTile(Icons.payment, '修改支付优惠', () {
                        _editNumber('修改支付优惠', _item.payDiscount, (v) {
                          provider.updateOrderItem(_item, payDiscount: v);
                        });
                      }),
                      _editTile(Icons.exposure_minus_1, '修改共减', () {
                        _editNumber('修改共减', _item.coDiscount, (v) {
                          provider.updateOrderItem(_item, coDiscount: v);
                        });
                      }),
                      _editTile(Icons.public, '修改进口税内容', () {
                        _editText('修改进口税内容', _item.taxContent, (v) {
                          provider.updateOrderItem(_item, taxContent: v);
                        });
                      }),
                      _switchTile(Icons.visibility_off, '隐藏进口税',
                          value: !_item.showTax, onChanged: (v) {
                        provider.updateOrderItem(_item, showTax: !v);
                        setSheetState(() {});
                      }),
                      _editTile(Icons.card_giftcard, '修改天猫积分', () {
                        _editTmallPoints(provider);
                      }),
                      // v1.9.87：赠品栏开关——没有赠品数据的订单也能手动调出来
                      _editTile(
                          Icons.redeem, _item.giftCount > 0 ? '隐藏赠品栏' : '显示赠品栏',
                          () {
                        if (_item.giftCount > 0) {
                          provider.updateOrderItem(_item, giftCount: 0);
                        } else {
                          provider.updateOrderItem(_item,
                              giftCount: 1,
                              giftTitle: _item.giftTitle.isEmpty
                                  ? '赠品'
                                  : _item.giftTitle);
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text('赠品栏已显示：单击改件数，双击换图，长按改名'),
                                  duration: Duration(seconds: 2)));
                        }
                        Navigator.of(ctx).pop();
                      }),
                      const Divider(height: 1),
                      _editTile(Icons.edit, '编辑商品（标题/规格/数量/实付价）', () {
                        _editProductFields(provider);
                      }),
                      ListTile(
                        leading:
                            const Icon(Icons.delete, color: Color(0xFFff0036)),
                        title: const Text('删除',
                            style: TextStyle(color: Color(0xFFff0036))),
                        onTap: () {
                          provider.removeItem(_item);
                          Navigator.of(ctx).pop();
                          Navigator.of(context).pop();
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _editTile(IconData icon, String label, VoidCallback onTap) {
    // 编辑菜单内的按钮：单击直接修改（入口双击、菜单内单击规则）
    return ListTile(
      leading: Icon(icon, color: const Color(0xFF666666), size: 22),
      title: Text(label, style: const TextStyle(fontSize: 14)),
      trailing:
          const Icon(Icons.chevron_right, color: Color(0xFFcccccc), size: 18),
      onTap: () {
        Navigator.of(context).pop();
        onTap();
      },
    );
  }

  Widget _switchTile(IconData icon, String label,
      {required bool value, required ValueChanged<bool> onChanged}) {
    return ListTile(
      leading: Icon(icon, color: const Color(0xFF666666), size: 22),
      title: Text(label, style: const TextStyle(fontSize: 14)),
      trailing: Switch(
        value: value,
        onChanged: onChanged,
        activeColor: const Color(0xFFff5000),
      ),
      // 整行可点击切换，修复只有点小开关才有反应的问题
      onTap: () => onChanged(!value),
    );
  }

  void _editNumber(String title, double initial, ValueChanged<double> onSave) {
    if (AppLock.blocked(context)) return; // v1.9.164 锁定防误触
    final controller = TextEditingController(text: initial.toStringAsFixed(2));
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(hintText: '请输入金额'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              final v = double.tryParse(controller.text.trim()) ?? initial;
              if (v >= 0) onSave(v);
              Navigator.of(ctx).pop();
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  void _editProductFields(CartProvider provider) {
    final titleCtrl = TextEditingController(text: _item.title);
    final specCtrl = TextEditingController(text: _item.configuration);
    final qtyCtrl = TextEditingController(text: '${_item.quantity}');
    final priceCtrl =
        TextEditingController(text: _item.price.toStringAsFixed(2));
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('编辑商品'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: titleCtrl,
                decoration: const InputDecoration(labelText: '商品标题')),
            TextField(
                controller: specCtrl,
                decoration:
                    const InputDecoration(labelText: '规格（如：蓝莓味80粒+柠檬味80粒）')),
            TextField(
                controller: qtyCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '数量')),
            TextField(
                controller: priceCtrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: '实付价（不含运费）')),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              final price =
                  double.tryParse(priceCtrl.text.trim()) ?? _item.price;
              final qty = int.tryParse(qtyCtrl.text.trim()) ?? _item.quantity;
              provider.updateOrderItem(
                _item,
                title: titleCtrl.text.trim(),
                configuration: specCtrl.text.trim(),
                quantity: qty,
                price: price,
              );
              Navigator.of(ctx).pop();
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }
}

/// v1.9.173：物流状态卡「竖向虚线」（卡车图标正下方 → 地址图标）
class _DashVerticalLinePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFFD9D9D9)
      ..strokeWidth = 1
      ..strokeCap = StrokeCap.round;
    const dash = 3.0;
    const gap = 3.0;
    var y = 0.0;
    while (y < size.height) {
      canvas.drawLine(
        Offset(size.width / 2, y),
        Offset(size.width / 2, (y + dash).clamp(0.0, size.height)),
        paint,
      );
      y += dash + gap;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
