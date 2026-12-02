import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../data/mock_data.dart';
import '../../models/models.dart';
import '../../providers/cart_provider.dart';
import '../../providers/material_pool_provider.dart';
import '../../utils/express_online.dart';
import '../../widgets/app_image.dart';
import '../../widgets/product_card.dart';

/// 物流跟踪节点（tag = 阶段标签：已签收/派送中/运输中/已揽收，对齐真实淘宝分组）
class _TraceNode {
  final String text;
  final String time;
  final String tag;
  const _TraceNode(this.text, this.time, {this.tag = ''});
}

/// 手机淘宝式物流详情页（v1.9.77 重做，对齐真实淘宝）：
/// - 上半屏可缩放地图（双指缩放/拖动，货车 + 预计送达气泡 + 收货地标记）
/// - 顶部悬浮头：状态 + 自动确认倒计时 + 客服/包裹/更多
/// - 公司行（复制/打电话）→ 最新一条物流 → 「查看更多物流明细 ›」底部弹层
/// - 送至固定收货地址 → 商品卡（查看全部订单信息）→ 商品推荐（同首页逻辑）
class LogisticsScreen extends StatefulWidget {
  /// 可选：从订单卡片进入时带上商品信息
  final OrderItem? item;
  final String shopName;

  /// v1.9.149：从独立物流单库（「物流」页）进入时带上物流单——
  /// 页面用物流单合成 OrderItem 展示；联网刷新/改单号后回写物流单库，
  /// 不碰订单列表（合成订单不在店铺里，严禁触发订单状态流转）
  final ExpressRecord? express;

  const LogisticsScreen(
      {super.key, this.item, this.shopName = '', this.express});

  @override
  State<LogisticsScreen> createState() => _LogisticsScreenState();
}

class _LogisticsScreenState extends State<LogisticsScreen> {
  /// v1.9.149：物流单模式时缓存合成的 OrderItem（状态改动落在同一个对象上）
  OrderItem? _syntheticItem;

  OrderItem? get item {
    final w = widget.item;
    if (w != null) return w;
    if (widget.express != null) {
      _syntheticItem ??= widget.express!.toOrderItem();
      return _syntheticItem;
    }
    return null;
  }

  /// v1.9.149：本次改动是否要回写独立物流单库（而非订单存储）
  bool get _isExpressMode => widget.express != null;

  // ===== 固定收货信息（对齐用户真实默认地址：淄博 中房大厦） =====
  static const _receiver = '黑山灰';
  static const _phoneMasked = '86-186****5652';
  static const _addrShort = '中房大厦C座1001';
  static const _addrFull = '山东省 淄博市 张店区 科苑街道 中房大厦C座1001';

  List<SearchResultItem>? _recPicks;
  bool _refreshingOnline = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // 假订单先分配抓包真实单号，再联网刷新（v1.9.88）
      // v1.9.149：物流单模式自带真实单号，跳过分配
      if (!_isExpressMode) _assignCapturedWaybill();
      _autoRefreshOnline();
    });
  }

  /// 无单号的假订单：从抓包运单池分配一个真实单号，
  /// 连带快递公司/官方头像/客服电话，之后即可联网实时跟踪
  void _assignCapturedWaybill() {
    final it = item;
    if (it == null || it.waybillNo.isNotEmpty) return;
    final provider = context.read<CartProvider>();
    final all = <OrderItem>[
      for (final s in provider.shops)
        for (final e in s.items)
          if (!identical(e, it)) e,
    ];
    final pool = all.where((e) => e.waybillNo.isNotEmpty).toList();
    if (pool.isEmpty) return;
    // v1.9.143：按"最少被借用"优先分配（同次数按订单号哈希打散）——
    // 此前纯哈希取模，池子小时一堆假订单全分到同一个单号
    // （用户反馈"全是这个顺丰单号"），现在各家快递均匀摊开
    final borrowCount = <String, int>{};
    for (final e in all) {
      if (e.waybillBorrowed && e.waybillNo.isNotEmpty) {
        borrowCount[e.waybillNo] = (borrowCount[e.waybillNo] ?? 0) + 1;
      }
    }
    final seed = it.orderNo.isEmpty ? it.title.hashCode : it.orderNo.hashCode;
    OrderItem donor = pool.first;
    var bestScore = 1 << 62;
    for (final d in pool) {
      final c = borrowCount[d.waybillNo] ?? 0;
      final score = c * 1000000 + ((seed + d.waybillNo.hashCode) & 0xFFFFF);
      if (score < bestScore) {
        bestScore = score;
        donor = d;
      }
    }
    // v1.9.101：标记为借用单号——v1.9.143 起借用单号也可联网刷新
    // （刷新拉的就是该单号真实物流，正是借用目的），标记仅用于统计分配
    it.waybillBorrowed = true;
    provider.updateOrderItem(
      it,
      waybillNo: donor.waybillNo,
      shipCompany: donor.shipCompany.isNotEmpty ? donor.shipCompany : null,
      shipLogo: donor.shipLogo.isNotEmpty ? donor.shipLogo : null,
      shipPhone: donor.shipPhone.isNotEmpty ? donor.shipPhone : null,
    );
    if (mounted) setState(() {});
  }

  /// 打开物流页自动联网更新：
  /// - 最新轨迹 6 小时内不重复拉（apizero 匿名额度 30 次/天）
  /// - force=true 时跳过 6h 限频（手动改单号/抓包覆盖后必须立即联网刷新，
  ///   v1.9.100 修复：此前覆盖单号后被 6h 限频挡住，用户感知"不能实时更新"）
  /// - 拉到已签收 → 订单自动跳「待确认收货」
  Future<void> _autoRefreshOnline({bool force = false}) async {
    final it = item;
    if (it == null) return;
    if (_refreshingOnline) {
      // v1.9.144：手动长按撞上正在进行的上一次刷新时给明确反馈，
      // 不再静默丢弃（此前直接 return，用户感知"长按联网更新没反应"）
      if (force && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('正在联网刷新中，请稍候…'),
          duration: Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ));
      }
      return;
    }
    // 只跟踪真实/手动覆盖的单号；空单号（派生假号）不联网
    final waybill = it.waybillNo.trim();
    if (waybill.isEmpty) {
      // v1.9.101：手动刷新给明确反馈，不再静默无反应
      if (force && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('该订单暂无快递单号，双击公司行填写单号后可联网刷新'),
          duration: Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
        ));
      }
      return;
    }
    // v1.9.144：进页面的【自动】刷新跳过借用单号——借用单号多为顺丰/中通/申通
    // （免费接口要手机号后4位必失败），每次进物流页都跑一长串超时请求（最坏
    // 半分钟以上），期间把手动长按刷新也堵死（"长按没反应"的根因）；
    // 手动长按（force=true）仍然允许借用单号联网刷新（v1.9.143 保留）
    if (!force && it.waybillBorrowed) return;
    // v1.9.143：借用/覆盖的单号也允许联网刷新——拉回来的就是该单号
    // 真实物流，正是借用/覆盖的目的（此前跳过被用户反馈"联网更新不行"）；
    // 刷新成功后同步给所有共享该单号的订单，多处展示保持一致不"串单"
    final sharers = <OrderItem>[
      for (final s in context.read<CartProvider>().shops)
        for (final e in s.items)
          if (!identical(e, it) && e.waybillNo.trim() == waybill) e,
    ];
    if (!force) {
      final real = _realTraces;
      if (real != null) {
        final t = _parseT(real.first.time);
        if (t != null && DateTime.now().difference(t).inHours < 6) return;
      }
    }
    _refreshingOnline = true;
    try {
      final detected = await _detectCompany(waybill);
      // v1.9.144：全通道总耗时 20s 封顶（此前各通道串行超时叠加最坏
      // 近 1 分钟，期间长按刷新被堵死）
      final list = await _fetchTracesOnline(detected.$1, waybill)
          .timeout(const Duration(seconds: 20), onTimeout: () => null);
      if (!mounted) return;
      if (list == null || list.isEmpty) {
        // v1.9.101：拉取失败给明确反馈，不再静默无反应
        if (force) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('联网刷新失败：免费接口限流或网络异常，请稍后再试'),
            duration: Duration(seconds: 2),
            behavior: SnackBarBehavior.floating,
          ));
        }
        return;
      }
      final provider = context.read<CartProvider>();
      // v1.9.110：摘要写「派送中 预计今天送达」式短文案（对齐真实淘宝），
      // 不再把首条原始轨迹长文塞进订单列表
      final summary = ExpressOnline.summarize(list);
      final tracesJson = jsonEncode(list);
      provider.updateOrderItem(
        it,
        logisticsTraces: tracesJson,
        logistics: summary.isNotEmpty ? summary : it.logistics,
        // 公司/头像只在缺省时补，用户手动改过的绝不覆盖
        shipCompany:
            it.shipCompany.isEmpty && detected.$2.isNotEmpty ? detected.$2 : null,
        shipLogo: it.shipLogo.isEmpty && detected.$1.isNotEmpty
            ? _logoForComCode(detected.$1)
            : null,
      );
      // v1.9.143：同一单号的其他订单（借用/覆盖来的）同步同一份真实轨迹，
      // 处处一致（只同步轨迹与摘要，不动它们的订单状态）
      // v1.9.149：物流单模式——最新轨迹回写独立物流单库；本地订单列表里
      // 若恰好有同一单号的订单也同步一份（轨迹+摘要），但绝不触发订单状态流转
      final firstTag = (list.first['tag'] ?? '').toString();
      if (_isExpressMode) {
        provider.updateExpressRecord(ExpressRecord.fromOrderItem(it,
            shopName: widget.express!.shopName));
        for (final e in sharers) {
          provider.updateOrderItem(
            e,
            logisticsTraces: tracesJson,
            logistics: summary.isNotEmpty ? summary : e.logistics,
          );
        }
      } else {
        for (final e in sharers) {
          provider.updateOrderItem(
            e,
            logisticsTraces: tracesJson,
            logistics: summary.isNotEmpty ? summary : e.logistics,
          );
        }
        // 已签收 → 自动转「待确认收货」
        if (firstTag.contains('签收') &&
            CartProvider.statusCategory(it.statusTitle) == '待收货') {
          final shop = provider.shops.firstWhere((s) => s.items.contains(it),
              orElse: () => provider.shops.first);
          provider.updateOrderStatus(shop, it, '待确认收货');
        }
      }
      if (!mounted) return;
      setState(() {});
      // v1.9.171：隐藏「物流已联网更新」浮层提示（用户反馈不要显示，静默更新即可）
    } finally {
      _refreshingOnline = false;
    }
  }

  // ============ 数据：抓包真实时间线优先，本地生成兜底 ============

  /// 抓包真实全量时间线（logisticsTraces JSON [{"time","tag","text"}] 最新在前）
  List<_TraceNode>? get _realTraces {
    final raw = item?.logisticsTraces ?? '';
    if (raw.isEmpty) return null;
    try {
      final list = jsonDecode(raw) as List;
      final nodes = <_TraceNode>[];
      for (final e in list) {
        if (e is! Map) continue;
        final text = (e['text'] ?? '').toString();
        if (text.isEmpty) continue;
        nodes.add(_TraceNode(text, (e['time'] ?? '').toString(),
            tag: (e['tag'] ?? '').toString()));
      }
      return nodes.isEmpty ? null : nodes;
    } catch (_) {
      return null;
    }
  }

  /// 物流阶段：0=已下单 1=已付款 2=运输中 3=派送中 4=已签收
  int get _stage {
    final real = _realTraces;
    if (real != null) {
      final tag = real.first.tag;
      if (tag.contains('签收')) return 4;
      if (tag.contains('派送')) return 3;
      return 2;
    }
    final it = item;
    if (it == null) return 2;
    final st = it.statusTitle;
    final lg = it.logistics;
    if (st.contains('完成') || st.contains('签收') || st.contains('评价') ||
        lg.contains('签收')) {
      return 4;
    }
    if (lg.contains('派送')) return 3;
    if (it.shipTime.isNotEmpty ||
        st.contains('运输') ||
        st.contains('发货') ||
        st.contains('收货')) {
      return 2;
    }
    if (it.payTime.isNotEmpty || st.contains('付款')) return 1;
    return 0;
  }

  /// 头部大状态（对齐真实淘宝：已发货/运输中/派送中/已签收）
  String get _headStatus {
    switch (_stage) {
      case 4:
        return '已签收';
      case 3:
        return '派送中';
      case 2:
        final tag = _realTraces?.first.tag ?? '';
        return tag.isNotEmpty ? tag : '运输中';
      case 1:
        return '等待发货';
      default:
        return '已下单';
    }
  }

  /// 自动确认倒计时（付款后 10 天，已签收不显示）
  String get _countdown {
    if (_stage >= 4) return '';
    final it = item;
    final base = _parseT(it?.payTime ?? '') ?? _parseT(it?.createTime ?? '');
    if (base == null) return '还剩9天22小时自动确认';
    final deadline = base.add(const Duration(days: 10));
    var diff = deadline.difference(DateTime.now());
    if (diff.isNegative) diff = Duration.zero;
    return '还剩${diff.inDays}天${diff.inHours % 24}小时自动确认';
  }

  /// 地图气泡（对齐真实淘宝：已送达/派送中预计今天/运输中）
  /// v1.9.171：运输中不再瞎报「预计后天送达」——清关/干线等国际件可能停很多天，
  /// 跟真实物流对不上，改为诚实显示「运输中」。
  String get _etaBubble => switch (_stage) {
        4 => '已送达',
        3 => '派送中 预计今天送达',
        2 => '运输中',
        _ => '预计后天送达',
      };

  static DateTime? _parseT(String s) =>
      s.isEmpty ? null : DateTime.tryParse(s.replaceAll(' ', 'T'));

  static String _fmtT(DateTime t) =>
      '${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')} '
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  /// 快递公司：抓包真实公司优先，缺省按单号前缀推断，再缺省顺丰
  String get _company {
    final c = item?.shipCompany ?? '';
    if (c.isNotEmpty) return c;
    final no = item?.waybillNo ?? '';
    if (no.startsWith('YT')) return '圆通速递';
    if (no.startsWith('SF')) return '顺丰速运';
    if (no.startsWith('ZTO') || no.startsWith('7')) return '中通快递';
    return '顺丰速运';
  }

  /// 运单号：抓包真实单号优先，否则由订单号派生
  String get _waybillNo {
    final it = item;
    if (it == null) return 'SF3102886642157';
    if (it.waybillNo.isNotEmpty) return it.waybillNo;
    final digits = it.orderNo.replaceAll(RegExp(r'\D'), '');
    // v1.9.143：取订单号【后】13 位派生——同批抓包订单号前 13 位几乎相同，
    // 取前 13 位会把一堆订单派生成同一个 SF 单号（用户反馈"全是这个顺丰单号"）
    if (digits.length >= 13) {
      return 'SF${digits.substring(digits.length - 13)}';
    }
    return 'SF${digits.padLeft(13, '0')}';
  }

  /// 本地生成时间线（无抓包数据时的兜底，与订单状态一致）
  List<_TraceNode> _buildLocalTraces() {
    final it = item;
    final create = _parseT(it?.createTime ?? '') ?? DateTime.now();
    final pay = _parseT(it?.payTime ?? '');
    final ship = _parseT(it?.shipTime ?? '') ??
        (pay ?? create).add(const Duration(hours: 24));
    final traces = <_TraceNode>[];
    if (it != null && it.logistics.isNotEmpty) {
      traces.add(_TraceNode(it.logistics, '最新',
          tag: const ['', '', '运输中', '派送中', '已签收'][_stage]));
    }
    if (_stage >= 4) {
      traces.add(_TraceNode(
          '【淄博市】已签收，签收人：$_receiver。感谢使用$_company，期待再次为您服务',
          _fmtT(ship.add(const Duration(hours: 52))),
          tag: '已签收'));
    }
    if (_stage >= 3) {
      traces.add(_TraceNode(
          '【淄博市】包裹正在派送中，派件员：王林，电话：131****0996，请保持电话畅通',
          _fmtT(ship.add(const Duration(hours: 46))),
          tag: '派送中'));
    }
    if (_stage >= 2) {
      traces.addAll([
        _TraceNode('【淄博市】快件已到达【淄博转运中心】，准备发往下一站',
            _fmtT(ship.add(const Duration(hours: 26))), tag: '运输中'),
        _TraceNode('【金华市】快件已发车，发往【淄博转运中心】',
            _fmtT(ship.add(const Duration(hours: 14))), tag: '运输中'),
        _TraceNode('【金华市】$_company 已收取快件，揽件员：王师傅 138****6621',
            _fmtT(ship.add(const Duration(hours: 2))), tag: '已揽收'),
        _TraceNode('您的包裹已出库，等待配送，配送公司：$_company，发货单号[${_waybillNo}]',
            _fmtT(ship), tag: '已发货'),
        _TraceNode('商品已经下单', _fmtT(create), tag: '已下单'),
      ]);
    } else if (_stage == 1) {
      traces.add(_TraceNode(
          '订单已付款，商家正在备货，将在 48 小时内发出', _fmtT(pay ?? create),
          tag: '已下单'));
    }
    if (_stage <= 1) {
      traces.add(_TraceNode('商品已经下单', _fmtT(create), tag: '已下单'));
    }
    return traces;
  }

  List<_TraceNode> get _traces => _realTraces ?? _buildLocalTraces();

  /// 快递官方客服电话：抓包真实值优先，否则按公司名映射常见客服号
  String get _shipPhone {
    final p = item?.shipPhone ?? '';
    if (p.isNotEmpty) return p;
    const map = {
      '圆通': '95554',
      '申通': '95543',
      '中通': '95311',
      '顺丰': '95338',
      '韵达': '95546',
      '京东': '950616',
      '邮政': '11183',
      'EMS': '11183',
      '极兔': '956025',
      '百世': '95320',
      '德邦': '95353',
    };
    for (final e in map.entries) {
      if (_company.contains(e.key)) return e.value;
    }
    return '95338';
  }

  /// 快递公司品牌色（对齐真实淘宝物流页圆形头像底色）
  static const _brandColors = {
    '顺丰': Color(0xFF7B5AA6),
    '圆通': Color(0xFF5B6ABF),
    '中通': Color(0xFF4A90D9),
    '申通': Color(0xFFE8541E),
    '韵达': Color(0xFFF7B500),
    '京东': Color(0xFFE1251B),
    '邮政': Color(0xFF2E8B57),
    'EMS': Color(0xFF2E8B57),
    '极兔': Color(0xFFE1251B),
    '百世': Color(0xFF3B82F6),
    '德邦': Color(0xFF1E50A2),
    '丹鸟': Color(0xFFFF8C00),
    '菜鸟': Color(0xFF4A90D9),
  };

  Color get _brandColor {
    for (final e in _brandColors.entries) {
      if (_company.contains(e.key)) return e.value;
    }
    return const Color(0xFF7B5AA6);
  }

  /// 快递公司 logo：抓包官方 logo 优先（v1.9.79），缺省品牌色首字圆标
  Widget _courierLogo(double size) {
    final logo = item?.shipLogo ?? '';
    if (logo.isNotEmpty) {
      return ClipOval(child: AppImage(url: logo, width: size, height: size));
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: _brandColor,
        shape: BoxShape.circle,
      ),
      alignment: Alignment.center,
      child: Text(_company.characters.first,
          style: TextStyle(color: Colors.white, fontSize: size * 0.45)),
    );
  }

  void _copy(String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$label已复制'),
        duration: const Duration(seconds: 1),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  // ============ v1.9.80：双击公司行改单号（可联网识别公司+实时物流） ============

  /// 快递100 comCode → 中文公司名
  /// 快递公司官方 logo（v1.9.100 起走共享工具 ExpressOnline）
  static String _logoForComCode(String comCode) =>
      ExpressOnline.logoForComCode(comCode);

  /// 联网识别快递公司（v1.9.100 起走共享工具 ExpressOnline）
  /// 返回 (comCode, 中文公司名)，失败返回 ('','')
  static Future<(String, String)> _detectCompany(String waybill) =>
      ExpressOnline.detectCompany(waybill);

  /// 联网查询实时物流轨迹（v1.9.136：显式 com + 手机号后 4 位，修 autonumber 失效）
  Future<List<Map<String, String>>?> _fetchTracesOnline(
          String comCode, String waybill) =>
      ExpressOnline.fetchTraces(comCode, waybill,
          phone4: ExpressOnline.extractPhone4(_phoneMasked));

  /// 双击公司/单号行：修改快递单号（可选联网识别公司并拉取实时物流）
  void _editWaybill() {
    final it = item;
    if (it == null) return;
    final ctrl = TextEditingController(text: _waybillNo);
    var detecting = false;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('修改快递单号', style: TextStyle(fontSize: 16)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                decoration: const InputDecoration(
                  labelText: '快递单号',
                  hintText: '输入新单号，自动识别快递公司',
                ),
              ),
              const SizedBox(height: 8),
              Text(
                detecting ? '正在联网识别…' : '保存时自动识别公司并尝试拉取实时物流',
                style: const TextStyle(fontSize: 11, color: Color(0xFF999999)),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: detecting
                  ? null
                  : () async {
                      final no = ctrl.text.trim();
                      if (no.isEmpty) return;
                      setDlg(() => detecting = true);
                      final provider = context.read<CartProvider>();
                      // 1) 先按本地单号规则推断（v1.9.151：改用共享 detectLocal，
                      //    修掉此前 `startsWith('7')` 把中通国际误判成中通快递的问题），
                      //    再联网识别覆盖
                      final localGuess = ExpressOnline.detectLocal(no);
                      var company =
                          localGuess.$2.isNotEmpty ? localGuess.$2 : it.shipCompany;
                      final detected = await _detectCompany(no);
                      final comCode = detected.$1;
                      if (detected.$2.isNotEmpty) company = detected.$2;
                      // 2) 拉取实时物流轨迹（apizero 优先，快递100 兜底）
                      String traces = it.logisticsTraces;
                      var gotReal = false;
                      final list = await _fetchTracesOnline(comCode, no);
                      if (list != null && list.isNotEmpty) {
                        traces = jsonEncode(list);
                        gotReal = true;
                      }
                      if (!mounted) return;
                      // 手动填写的单号视为真实单号，清掉借用标记（v1.9.101）
                      it.waybillBorrowed = false;
                      provider.updateOrderItem(
                        it,
                        waybillNo: no,
                        shipCompany: company,
                        // 自动匹配快递公司官方头像（快递100 图床）
                        shipLogo: comCode.isNotEmpty
                            ? _logoForComCode(comCode)
                            : '',
                        logisticsTraces: traces,
                        // v1.9.110：摘要用「派送中 预计今天送达」式短文案
                        logistics: gotReal
                            ? ExpressOnline.summarize(list!)
                            : it.logistics,
                      );
                      // v1.9.149：物流单模式——改单号=换去重主键，
                      // 删旧物流单、把更新后的整条写回物流单库；
                      // 合成订单不在订单列表，绝不触发订单状态流转
                      if (_isExpressMode) {
                        provider.deleteExpressRecord(widget.express!.waybillNo);
                        provider.updateExpressRecord(ExpressRecord.fromOrderItem(
                            it,
                            shopName: widget.express!.shopName));
                      }
                      // 3) 实时轨迹已签收 → 订单自动跳「待确认收货」（v1.9.88；
                      //    v1.9.149 物流单模式跳过，无订单可转）
                      var signed = false;
                      if (gotReal && !_isExpressMode) {
                        final firstTag =
                            (jsonDecode(traces).first['tag'] ?? '').toString();
                        if (firstTag.contains('签收') &&
                            CartProvider.statusCategory(it.statusTitle) ==
                                '待收货') {
                          final shop = provider.shops.firstWhere(
                              (s) => s.items.contains(it),
                              orElse: () => provider.shops.first);
                          provider.updateOrderStatus(shop, it, '待确认收货');
                          signed = true;
                        }
                      }
                      if (!mounted) return;
                      Navigator.of(ctx).pop();
                      setState(() {});
                      final msg = gotReal
                          ? (signed
                              ? '单号已更新，快递已签收，订单已自动转为待确认收货'
                              : '单号已更新，已联网拉取实时物流')
                          : (comCode.isEmpty)
                              ? '已改用「$company」，但联网识别失败（请检查网络），保留原轨迹'
                              : '已识别「$company」并匹配官方头像，实时轨迹拉取失败（免费接口限流），保留原轨迹';
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: Text(msg),
                        duration: const Duration(seconds: 3),
                      ));
                    },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }

  // ============ v1.9.80：双击「包裹」选抓包物流覆盖当前页 ============
  void _showCapturedLogisticsPicker() {
    final it = item;
    if (it == null) return;
    final provider = context.read<CartProvider>();
    // 收集所有带抓包真实物流时间线的订单（排除当前单）
    // v1.9.143：必须同时有单号+轨迹——无单号的条目覆盖过去也没法联网跟踪，
    // 且弹窗里只显示"快递"两个字没法选（用户反馈"抓包的快递不显示单号"）
    final candidates = <OrderItem>[];
    for (final shop in provider.shops) {
      for (final e in shop.items) {
        if (identical(e, it)) continue;
        if (e.waybillNo.isEmpty) continue;
        final raw = e.logisticsTraces.trim();
        if (raw.isEmpty) continue;
        try {
          if ((jsonDecode(raw) as List).isEmpty) continue;
        } catch (_) {
          continue;
        }
        candidates.add(e);
      }
    }
    if (candidates.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('暂无抓包物流可用：请先用同步脚本抓取真实订单物流'),
        duration: Duration(seconds: 2),
      ));
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (sheetCtx) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.4,
        maxChildSize: 0.9,
        expand: false,
        builder: (_, ctrl) => Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Text('选择抓包物流覆盖当前订单',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            ),
            Expanded(
              child: ListView.builder(
                controller: ctrl,
                itemCount: candidates.length,
                itemBuilder: (_, i) {
                  final e = candidates[i];
                  String latest = '';
                  try {
                    final list = jsonDecode(e.logisticsTraces) as List;
                    if (list.isNotEmpty) {
                      latest = (list.first['text'] ?? '').toString();
                    }
                  } catch (_) {}
                  return ListTile(
                    leading: CircleAvatar(
                      radius: 14,
                      backgroundColor: const Color(0xFF7B5AA6),
                      child: Text(
                        e.shipCompany.isNotEmpty
                            ? e.shipCompany.characters.first
                            : '递',
                        style: const TextStyle(
                            color: Colors.white, fontSize: 12),
                      ),
                    ),
                    title: Text(
                      '${e.shipCompany.isNotEmpty ? e.shipCompany : '快递'} '
                      '${e.waybillNo}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(latest,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 11, color: Color(0xFF999999))),
                    onTap: () {
                      // v1.9.113：覆盖来的单号属于其他订单，先标记为借用
                      // （须在 updateOrderItem 之前置位，其内部会持久化）——
                      // 不再强制联网刷新（v1.9.100 的强制刷新会把该单号原订单的
                      // 最新物流拉进来，用户反馈"刷新串单"）；抓包时间线本身
                      // 就是真实完整轨迹，直接展示即可
                      it.waybillBorrowed = true;
                      // 覆盖：公司/单号/logo/电话/全量时间线/横幅最新一条
                      provider.updateOrderItem(
                        it,
                        shipCompany: e.shipCompany,
                        waybillNo: e.waybillNo,
                        shipLogo: e.shipLogo,
                        shipPhone: e.shipPhone,
                        logisticsTraces: e.logisticsTraces,
                        logistics: latest.isNotEmpty ? latest : e.logistics,
                      );
                      Navigator.of(sheetCtx).pop();
                      setState(() {});
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                        content: Text('已用抓包真实物流覆盖当前订单（该单号属其他订单，不联网刷新）'),
                        duration: Duration(seconds: 2),
                      ));
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ============ 页面结构 ============

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Scaffold(
      backgroundColor: const Color(0xFFF5F5F5),
      body: Column(
        children: [
          // 上半屏：可缩放地图 + 悬浮头
          SizedBox(
            height: 300 + top,
            child: Stack(
              children: [
                Positioned.fill(child: _buildMap()),
                Positioned(
                  top: top + 4,
                  left: 4,
                  right: 8,
                  child: _buildHeader(),
                ),
              ],
            ),
          ),
          // 下半屏：物流信息 + 商品 + 推荐
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                _buildLogisticsCard(),
                const SizedBox(height: 10),
                _buildAddrCard(),
                const SizedBox(height: 10),
                if (item != null) _buildProductCard(),
                const SizedBox(height: 10),
                _buildRecommend(),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 悬浮头：返回 + 状态/倒计时（左），客服/包裹/更多（右）
  Widget _buildHeader() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          onTap: () => Navigator.of(context).pop(),
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.9),
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.arrow_back_ios,
                size: 16, color: Colors.black87),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_headStatus,
                  style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1A1A1A))),
              if (_countdown.isNotEmpty)
                Text(_countdown,
                    style: const TextStyle(
                        fontSize: 11, color: Color(0xFF666666))),
            ],
          ),
        ),
        _headerAction(Icons.chat_bubble_outline, '客服'),
        const SizedBox(width: 12),
        // 双击「包裹」：选择抓包订单的真实物流覆盖当前页（v1.9.80）
        // v1.9.149：物流单模式没有订单载体，隐藏该操作
        _headerAction(Icons.inventory_2_outlined, '包裹',
            onDoubleTap: _isExpressMode ? null : _showCapturedLogisticsPicker),
        const SizedBox(width: 12),
        _headerAction(Icons.more_horiz, ''),
      ],
    );
  }

  Widget _headerAction(IconData icon, String label,
      {VoidCallback? onDoubleTap}) {
    return GestureDetector(
      onDoubleTap: onDoubleTap,
      behavior: HitTestBehavior.opaque,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20, color: const Color(0xFF333333)),
          if (label.isNotEmpty)
            Text(label,
                style:
                    const TextStyle(fontSize: 9, color: Color(0xFF333333))),
        ],
      ),
    );
  }

  /// 真实地图（v1.9.78 起，对齐手机淘宝 1:1）：高德在线瓦片 + 可缩放拖动，
  /// 中心 = 淄博中房大厦（华光路）。瓦片加载失败时底层自绘地图兜底。
  static const _ziboCenter = LatLng(36.8135, 118.0548);

  Widget _buildMap() {
    return Stack(
      children: [
        // 兜底：自绘风格化地图（瓦片无网/加载慢时可见）
        Positioned.fill(child: CustomPaint(painter: _ZiboMapPainter())),
        // 真实高德瓦片地图（缩放手感与淘宝一致）
        Positioned.fill(
          child: FlutterMap(
            options: MapOptions(
              initialCenter: _ziboCenter,
              initialZoom: 16,
              minZoom: 10,
              maxZoom: 18,
              interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.pinchZoom |
                      InteractiveFlag.drag |
                      InteractiveFlag.doubleTapZoom),
            ),
            children: [
              TileLayer(
                urlTemplate:
                    'https://webrd0{s}.is.autonavi.com/appmaptile?lang=zh_cn&size=1&scale=1&style=8&x={x}&y={y}&z={z}',
                subdomains: const ['1', '2', '3', '4'],
                userAgentPackageName: 'com.taobao.clone',
              ),
              MarkerLayer(
                markers: [
                  Marker(
                    point: _ziboCenter,
                    width: 120,
                    height: 110,
                    alignment: Alignment.topCenter,
                    child: _mapMarker(),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 地图中心标记：预计送达气泡 + 货车 + 收货地（对齐真实淘宝）
  Widget _mapMarker() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: AppColors.primary,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(_etaBubble,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600)),
        ),
        Container(width: 2, height: 8, color: AppColors.primary),
        const Icon(Icons.local_shipping, color: Color(0xFF5B3A29), size: 30),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: const Color(0xFFDDDDDD)),
          ),
          child: const Text('收  淄博市',
              style: TextStyle(fontSize: 10, color: Color(0xFF333333))),
        ),
      ],
    );
  }

  /// 物流卡：公司行（复制/打电话）+ 最新一条 + 查看更多物流明细
  Widget _buildLogisticsCard() {
    final latest = _traces.first;
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
      child: Column(
        children: [
          // 公司行（双击公司/单号区域：修改单号，联网识别公司/拉取实时物流；
          // 长按：跳过 6h 限频强制联网刷新最新轨迹，v1.9.100）
          Row(
            children: [
              Expanded(
                child: GestureDetector(
                  onDoubleTap: _editWaybill,
                  onLongPress: () {
                    // v1.9.144：刷新中的提示持续显示直到结果被替换（此前 1 秒
                    // 就消失，之后十几秒无任何反馈，用户感知"没反应"）
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                      content: Text('正在联网刷新最新物流…'),
                      duration: Duration(seconds: 15),
                    ));
                    _autoRefreshOnline(force: true);
                  },
                  behavior: HitTestBehavior.opaque,
                  child: Row(
                    children: [
                      _courierLogo(26),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('$_company $_waybillNo',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF1A1A1A))),
                      ),
                    ],
                  ),
                ),
              ),
              GestureDetector(
                onTap: () => _copy(_waybillNo, '运单号'),
                child: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Text('复制',
                      style:
                          TextStyle(fontSize: 12, color: Color(0xFF666666))),
                ),
              ),
              const SizedBox(width: 14),
              GestureDetector(
                onTap: () => _copy(_shipPhone, '快递客服电话'),
                child: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Text('打电话',
                      style:
                          TextStyle(fontSize: 12, color: Color(0xFF666666))),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // 最新一条物流（阶段标签 + 时间 橙色）
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 3),
                child: Icon(Icons.fiber_manual_record,
                    size: 10, color: AppColors.primary),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            '${latest.tag.isNotEmpty ? '${latest.tag}  ' : ''}${latest.time}',
                            style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: AppColors.primary),
                          ),
                        ),
                        if (latest.tag.contains('发货') &&
                            !latest.tag.contains('签收')) ...[
                          const Spacer(),
                          const Text('预计今天18:33前揽收',
                              style: TextStyle(
                                  fontSize: 11,
                                  color: AppColors.primary)),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(latest.text,
                        style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF666666),
                            height: 1.4)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // 查看更多物流明细 → 底部弹层
          GestureDetector(
            onTap: _showTraceSheet,
            behavior: HitTestBehavior.opaque,
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 10),
              child: Row(
                children: [
                  Icon(Icons.radio_button_unchecked,
                      size: 10, color: Color(0xFFBBBBBB)),
                  SizedBox(width: 8),
                  Text('查看更多物流明细',
                      style:
                          TextStyle(fontSize: 12, color: Color(0xFF999999))),
                  Icon(Icons.chevron_right,
                      size: 14, color: Color(0xFFBBBBBB)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 送至地址卡（固定淄博 中房大厦）
  Widget _buildAddrCard() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(14),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(Icons.radio_button_unchecked,
                size: 12, color: Color(0xFFBBBBBB)),
          ),
          SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('送至  $_addrShort',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF1A1A1A))),
                SizedBox(height: 4),
                Row(
                  children: [
                    Text('$_receiver  $_phoneMasked',
                        style: TextStyle(
                            fontSize: 12, color: Color(0xFF999999))),
                    SizedBox(width: 6),
                    Text('号码保护中',
                        style: TextStyle(
                            fontSize: 10, color: Color(0xFFBBBBBB))),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 商品卡：店铺 + 商品行 + 查看全部订单信息（对齐真实淘宝）
  Widget _buildProductCard() {
    final it = item!;
    final total = it.price * it.quantity;
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(14),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                    widget.shopName.isNotEmpty ? widget.shopName : '海外专营店',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF1A1A1A))),
              ),
              const Icon(Icons.chevron_right,
                  size: 16, color: Color(0xFFBBBBBB)),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: AppImage(url: it.imageUrl, width: 56, height: 56),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(it.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 13, color: Color(0xFF1A1A1A))),
                        ),
                        const SizedBox(width: 8),
                        Text('¥${it.price.toStringAsFixed(2)}',
                            style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF1A1A1A))),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Expanded(
                          child: Text(it.configuration,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 11, color: Color(0xFF999999))),
                        ),
                        Text('~¥${(total + 11).toStringAsFixed(2)}',
                            style: const TextStyle(
                                fontSize: 11,
                                color: Color(0xFFBBBBBB),
                                decoration: TextDecoration.lineThrough)),
                        const SizedBox(width: 6),
                        Text('x${it.quantity}',
                            style: const TextStyle(
                                fontSize: 11, color: Color(0xFF999999))),
                      ],
                    ),
                    const SizedBox(height: 4),
                    const Text('7天价保  7天无理由退货  正品保障',
                        style: TextStyle(
                            fontSize: 10, color: Color(0xFF2E7D32))),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          GestureDetector(
            onTap: () => Navigator.of(context).pop(),
            child: const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text('查看全部订单信息',
                    style: TextStyle(fontSize: 12, color: Color(0xFF999999))),
                Icon(Icons.keyboard_arrow_down,
                    size: 14, color: Color(0xFFBBBBBB)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 商品推荐：与首页推荐同逻辑（素材池优先，内置 mock 兜底）
  Widget _buildRecommend() {
    final pool = context.watch<MaterialPoolProvider>();
    if (!pool.loading && _recPicks == null) {
      _recPicks = pool.recommendGoods(6);
    }
    final picks = _recPicks ??
        (([...MockData.guessLikeGoods]..shuffle(Random(20260904)))
            .take(6)
            .toList());
    return Column(
      children: [
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 0.62,
          ),
          itemCount: picks.length,
          itemBuilder: (_, i) => ProductCard(item: picks[i]),
        ),
      ],
    );
  }

  /// 「查看更多物流明细」底部弹层：完整时间线 + 底部收货地址（对齐真实淘宝）
  void _showTraceSheet() {
    final traces = _traces;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (_) => DraggableScrollableSheet(
        initialChildSize: 0.75,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        expand: false,
        builder: (_, ctrl) => Column(
          children: [
            // 标题栏
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
              child: Row(
                children: [
                  const Expanded(
                    child: Center(
                      child: Text('详细信息',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w700)),
                    ),
                  ),
                  GestureDetector(
                    onTap: () => Navigator.of(context).pop(),
                    child: const Icon(Icons.close,
                        size: 22, color: Color(0xFF666666)),
                  ),
                ],
              ),
            ),
            // 公司行
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  _courierLogo(22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('$_company $_waybillNo',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600)),
                  ),
                  GestureDetector(
                    onTap: () => _copy(_waybillNo, '运单号'),
                    child: const Text('复制',
                        style: TextStyle(
                            fontSize: 12, color: Color(0xFF666666))),
                  ),
                  const SizedBox(width: 14),
                  GestureDetector(
                    onTap: () => _copy(_shipPhone, '快递客服电话'),
                    child: const Text('打电话',
                        style: TextStyle(
                            fontSize: 12, color: Color(0xFF666666))),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            const Divider(height: 1, color: Color(0xFFF0F0F0)),
            // 完整时间线
            Expanded(
              child: ListView.builder(
                controller: ctrl,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                itemCount: traces.length + 1,
                itemBuilder: (_, i) {
                  if (i == traces.length) {
                    // 底部收货地址（对齐真实淘宝弹层）
                    return Container(
                      margin: const EdgeInsets.symmetric(vertical: 14),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF7F8FA),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.location_on_outlined,
                              size: 16, color: Color(0xFF999999)),
                          SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '$_receiver，186****5652，$_addrFull',
                              style: TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFF666666),
                                  height: 1.5),
                            ),
                          ),
                        ],
                      ),
                    );
                  }
                  final n = traces[i];
                  return _sheetTraceRow(n, isFirst: i == 0);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 弹层时间线行：阶段标签(粗体) + 时间 + 文案
  Widget _sheetTraceRow(_TraceNode n, {required bool isFirst}) {
    final headColor = isFirst ? AppColors.primary : const Color(0xFF1A1A1A);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 16,
            child: Column(
              children: [
                Container(
                  width: 8,
                  height: 8,
                  margin: const EdgeInsets.only(top: 5),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: isFirst
                        ? AppColors.primary
                        : Colors.transparent,
                    border: Border.all(
                        color: isFirst
                            ? AppColors.primary
                            : const Color(0xFFCCCCCC),
                        width: 1.5),
                  ),
                ),
                Expanded(
                  child: Container(
                      width: 1, color: const Color(0xFFEEEEEE)),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${n.tag.isNotEmpty ? '${n.tag}  ' : ''}${n.time}',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: headColor),
                  ),
                  const SizedBox(height: 3),
                  Text(n.text,
                      style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF666666),
                          height: 1.4)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 淄博张店风格化自绘地图（中房大厦周边，可缩放）
class _ZiboMapPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    // 底色（浅灰绿，仿高德浅色底图）
    canvas.drawRect(
        Rect.fromLTWH(0, 0, w, h), Paint()..color = const Color(0xFFEDF2EC));

    final road = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final block = Paint()..color = const Color(0xFFE3EAE2);
    final park = Paint()..color = const Color(0xFFD5E8D0);
    final water = Paint()..color = const Color(0xFFCFE3F0);

    // 地块
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(w * .06, h * .06, w * .3, h * .22),
            const Radius.circular(6)),
        block);
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(w * .62, h * .08, w * .3, h * .18),
            const Radius.circular(6)),
        park);
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(w * .08, h * .66, w * .26, h * .24),
            const Radius.circular(6)),
        block);
    canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(w * .68, h * .7, w * .24, h * .2),
            const Radius.circular(6)),
        water);

    // 路网（横竖主路 + 斜路）
    road.strokeWidth = 14;
    canvas.drawLine(Offset(0, h * .42), Offset(w, h * .38), road); // 华光路
    road.strokeWidth = 10;
    canvas.drawLine(Offset(w * .46, 0), Offset(w * .5, h), road); // 纵路
    canvas.drawLine(Offset(0, h * .72), Offset(w, h * .78), road);
    canvas.drawLine(Offset(w * .16, 0), Offset(w * .12, h), road);
    road.strokeWidth = 5;
    canvas.drawLine(Offset(w * .78, 0), Offset(w * .86, h), road);
    canvas.drawLine(Offset(0, h * .18), Offset(w, h * .14), road);

    // 文字标注
    void label(String text, double x, double y,
        {double size = 11, Color color = const Color(0xFF7A8A7C)}) {
      final tp = TextPainter(
        text: TextSpan(
            text: text, style: TextStyle(fontSize: size, color: color)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(x, y));
    }

    label('中房大厦(华光路)', w * .6, h * .3, size: 13, color: const Color(0xFF556255));
    label('中房教育综合体', w * .56, h * .44);
    label('卓霖装饰', w * .82, h * .46);
    label('食养生鲜\n生活超市', w * .2, h * .5, size: 10);
    label('中国移动', w * .4, h * .52);
    label('中房天玺', w * .9, h * .28, size: 10);
    label('庞氏推拿', w * .5, h * .12, size: 10);
    label('东1门', w * .88, h * .04, size: 10);
    label('5号楼', w * .54, h * .08, size: 10);
    label('P', w * .1, h * .58, size: 12, color: const Color(0xFF7B8FDD));
    label('P', w * .5, h * .62, size: 12, color: const Color(0xFF7B8FDD));
    label('P', w * .04, h * .36, size: 12, color: const Color(0xFF7B8FDD));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
