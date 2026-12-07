/// 数据模型层（全新架构：不可变模型 + 手写 fromJson）
library;

import 'dart:convert';

// ============================= 首页 =============================

/// 金刚区入口项
class KingKongItem {
  final String title;
  final String picUrl;
  final String jumpUrl;

  const KingKongItem({
    required this.title,
    required this.picUrl,
    this.jumpUrl = '',
  });

  factory KingKongItem.fromJson(Map<String, dynamic> json) => KingKongItem(
        title: json['title'] ?? '',
        picUrl: json['pic_url'] ?? '',
        jumpUrl: json['jump_url'] ?? '',
      );
}

/// 新品推荐卡片项
class RecommendItem {
  final String title;
  final String subtitle;
  final String picUrl;
  final String bgColor;
  final String titleColor;
  final String subtitleColor;

  const RecommendItem({
    required this.title,
    required this.subtitle,
    required this.picUrl,
    this.bgColor = '#ffffff',
    this.titleColor = '#333333',
    this.subtitleColor = '#fd4f51',
  });

  factory RecommendItem.fromJson(Map<String, dynamic> json) => RecommendItem(
        title: json['title'] ?? '',
        subtitle: json['subtitle'] ?? '',
        picUrl: json['pic_url'] ?? '',
        bgColor: json['bg_color'] ?? '#ffffff',
        titleColor: json['title_color'] ?? '#333333',
        subtitleColor: json['subtitle_color'] ?? '#fd4f51',
      );
}

/// 首页顶部 Tab（猜你喜欢等）
class HomeTab {
  final String title;
  final String subtitle;

  const HomeTab({required this.title, this.subtitle = ''});
}

/// 首页新版图标入口（圆形彩色徽标 + 文字，离线绘制）
class HomeIconEntry {
  final String title; // 图标下方文字
  final String badge; // 圆形徽标内文字（1-2 字）
  final int color; // 徽标主色 0xFFRRGGBB
  final String? asset; // 真实图标 PNG 路径（优先于 badge 渲染）

  const HomeIconEntry(this.title, this.badge, this.color, [this.asset]);
}

/// 首页"淘宝直播/百亿补贴"四卡栏目
class HomeLiveCard {
  final String title;
  final int titleColor;
  final String imageUrl; // 本地 asset 路径
  final String priceText;
  final int priceColor;

  const HomeLiveCard({
    required this.title,
    required this.titleColor,
    required this.imageUrl,
    required this.priceText,
    required this.priceColor,
  });
}

// ============================= 搜索 =============================

/// 搜索结果项
class SearchResultItem {
  final String imageUrl;
  final String title;
  final String shopName;
  final String price;
  final String commentCount;
  final String goodRate;
  final String coupon;
  final String discount;

  /// 发货地（空串时不展示；搜索结果由 MockData.searchGoods 填充）
  final String shipFrom;

  const SearchResultItem({
    required this.imageUrl,
    required this.title,
    required this.shopName,
    required this.price,
    this.commentCount = '',
    this.goodRate = '',
    this.coupon = '',
    this.discount = '',
    this.shipFrom = '',
  });

  /// 复制并替换发货地（其余字段保持不变）
  SearchResultItem withShipFrom(String from) => SearchResultItem(
        imageUrl: imageUrl,
        title: title,
        shopName: shopName,
        price: price,
        commentCount: commentCount,
        goodRate: goodRate,
        coupon: coupon,
        discount: discount,
        shipFrom: from,
      );
}

// ============================= 购物车 =============================

enum ShopType { tianMao, taoBao }

/// 购物车商品（订单项）
class OrderItem {
  String imageUrl;
  String title;
  String configuration;

  /// v1.9.146：订单级店铺头像——真实淘宝按订单存下单时的店铺头像快照，
  /// 同一家店不同订单的头像可以不一样（店铺改过头像后老订单仍是旧头像）。
  /// 非空时详情页/退款页优先显示它，空=回退店铺组级 shopAvatar。
  String shopAvatar;

  final int stock;
  double price;
  double? originalPrice; // 划线价（平台加补前）
  final List<String> discountLabels; // 立减/补贴/官方立减 标签
  final List<String> serviceTags; // 退货宝/大促价保/超级爆款
  final String taxInfo; // "进口税·价格已含税"
  int quantity;
  bool isSelected;

  // ===== 订单编辑字段（3.4 待发货/待收货可修改）=====
  String statusTitle; // 状态标题，如"运输中""已发货"
  String countDown; // 倒计时文字，如"还剩2天自动确认"
  String countDownDeadline; // 倒计时截止时间戳（ISO，空=不自动倒数；v1.9.151 起支持设置后自动倒数并归零跳交易成功）
  String logistics; // 物流状态，如"已揽件·预计后天送达"
  String createTime; // 创建时间
  String payTime; // 付款时间
  String shipTime; // 发货时间
  bool showShipTime; // 是否显示发货时间行（眼睛开关可隐藏）
  String address; // 地址
  String receiver; // 收件人
  String phone; // 收件人手机号（v1.9.152：默认空=显示脱敏 86-186****5652，可编辑改完整号）
  bool isSigned; // 是否已签收
  String returnText; // 7天无理由/15天退货 文字
  String deliveryText; // 签收/派送文字

  /// 展示用服务标签（v1.9.81：列表绿标签/详情红标签同源）
  /// v1.9.102：detailTags 非空（抓包真实标签）时原样照搬，不再混入
  /// returnText——真实淘宝订单标签与抓包一一对应，混入会多出标签；
  /// detailTags 为空时才回退 returnText，全部为空补默认标签
  List<String> get displayTags {
    final raw = <String>[
      ...detailTags,
      if (detailTags.isEmpty && returnText.trim().isNotEmpty) returnText.trim(),
    ];
    final result = <String>[];
    for (final t in raw) {
      final tag = t.trim();
      if (tag.isEmpty) continue;
      final covered = raw.any((o) => o.trim() != tag && o.trim().contains(tag));
      if (!covered && !result.contains(tag)) result.add(tag);
    }
    if (result.isEmpty) {
      // v1.9.103：强制对齐过抓包的订单不补默认标签（抓包=没有标签就是没有）
      return tagsForced ? const [] : const ['极速退款', '7天无理由退货'];
    }
    return result;
  }

  bool showOnTime; // 是否显示"准时送达"行
  String onTimeText; // 准时送达文字
  int onTimeStyle; // 准时送达卡片样式：0单排"预计送达"/1双排"承诺+送货上门"（-1=随机）
  String onTimeText2; // 双排样式第二行文字，如"送货上门"

  // ===== 3.4 订单详情页字段 =====
  String deliveryPromise; // 待发货承诺文案，如"承诺48小时内发货"（显示在地址下方）
  String deliveryPromiseSub; // 承诺行灰色副标题，如"本月平均4天内发货"（空=隐藏）
  bool showDeliveryPromise; // 是否显示"承诺发货"行
  String
      shipPromise; // 待发货灰框时间文案，如"今天13:46前发货"/"预计明天到达"/"预售，9月17日13:39前发货"（空=按标题确定性生成）
  String paymentMethod; // 支付方式
  String orderNo; // 订单编号（订单信息行）：5127 开头 19 位
  String alipayTradeNo; // 支付宝交易号：付款时间前8位 + 20位随机 = 28 位
  String wechatTradeNo; // 微信交易号：付款时间前8位 + 20位随机 = 28 位
  double productTotal; // 商品总价（明细）
  double shopDiscount; // 店铺优惠金额
  bool showShopDiscount; // 是否显示店铺优惠
  double platformCoupon; // 平台优惠券金额
  String platformCouponLabel; // 平台优惠券门槛文案
  String shopDiscountLabel; // 店铺优惠右侧标签（超级立减/官方立减等，v1.9.97）
  bool showStyleBtn; // 是否显示「更换款式」按钮（v1.9.98，⋯菜单可关）
  bool showPlatformCoupon; // 是否显示平台优惠券
  double payDiscount; // 支付优惠金额（v1.9.142）
  String payDiscountLabel; // 支付优惠右侧标签（支付立减/银行卡立减等）
  bool showPayDiscount; // 是否显示支付优惠行（默认 false 不显示）
  double coDiscount; // 共减金额
  double shippingFee; // 运费金额（默认 0）
  bool showShippingFee; // 是否显示运费行（默认 false）
  String taxContent; // 进口税内容
  bool showTax; // 是否显示进口税
  List<String> detailTags; // 详情页红色标签（极速退款/7天无理由等）
  /// v1.9.103：导入页「强制覆盖绿色标签」写入的标记——true 表示标签已以
  /// 抓包为准强制对齐过；此时即使 detailTags 为空也不补默认标签
  /// （真实订单该商品就是没有服务标签，默认标签反而对不上）
  bool tagsForced;

  // ===== 赠品栏（v1.9.85 起，抓包/手动编辑；0=不显示赠品行） =====
  int giftCount; // 赠品件数
  String giftImage; // 赠品缩略图（URL 或本地路径，空=灰色占位）
  String giftTitle; // 赠品名称（展开/提示用）
  List<String>
      giftImages; // 赠品缩略图列表（v1.9.102：抓包 gifts 数组全部图片，展示多张缩略图；空时回退 giftImage 单图）

  // ===== 优惠明细（v1.9.93 起，抓包 detailv2/手动编辑） =====
  // JSON 数组：[{"group":"shop|platform","name":"官方立减","sub":"立减优惠","amount":57.0}]
  // 空 = 详情页按店铺优惠/平台优惠总额自动拆分展示
  String discountDetails;

  // 列表页价格行显示/隐藏（image#2 红框区域）
  bool showPlatformPriceRow; // 平台加补后
  bool showCouponPriceRow; // 领消费券后约
  bool showTaxInfoLine; // 进口税·价格已含税

  // ===== 天猫积分 =====
  int tmallPoints; // 天猫积分数
  bool showTmallPoints; // 是否展示天猫积分

  // ===== 退款/售后字段（3.4 退款详情页） =====
  String refundStatus; // 退款状态：待商家退款/退款成功/退款结束
  String refundTitle; // 退款大标题
  String refundSubtitle; // 退款副标题（空=自动生成）
  double refundAmount; // 退款金额（<=0 时自动取实付价）
  String refundMethod; // 退款方式：支付宝/银行卡/微信支付
  String refundLogistics; // 退款物流（空=不显示物流卡）
  String refundApplyTime; // 申请时间
  String refundDoneTime; // 完成时间
  int refundBarStyle; // 售后卡片退款条样式：0极速退款/1退款金额/2支付渠道/3平台支持退款（-1=待随机生成）
  double refundDiscount; // 退款优惠金额（随机生成，0=无）
  bool showRefundDiscount; // 是否在退款条显示优惠
  String refundBarBoldText; // 退款条黑粗体部分自定义文案（空=跟随退款状态自动）
  String refundBarGreyText; // 退款条灰色部分自定义文案（空=按 refundBarStyle 自动生成）

  // ===== 退款详情扩展字段（3.5 整改新增） =====
  String refundNumber; // 退款编号（4 开头 17 位，留空=自动生成）
  String refundReason; // 退款原因（可选，留空=未选择）
  bool isInstantRefund; // 是否未发货秒退（控制"未发货秒退"横幅显示）
  bool showInstantRefundBanner; // 是否显示"未发货秒退"横幅（用户可关）
  bool hasFreightInsurance; // 是否有运费保障
  double freightInsuranceAmount; // 运费保障金额（元）
  int returnedCoins; // 退回淘金币数（0=不显示该行）
  bool refundInfoCollapsed; // 协商历史是否折叠（true=折叠，显示"查看全部售后信息"）
  bool showHelpSection; // 是否显示"您是否遇到以下问题？"反馈区
  bool showShipDetailBtn; // 是否显示"寄件详情"按钮（退款成功状态）

  // ===== 物流字段（3.6 抓包导入真实物流） =====
  String shipCompany; // 快递公司名，如"顺丰速运"（空=按旧逻辑写死顺丰）
  String waybillNo; // 运单号（空=按订单号派生）
  bool waybillBorrowed; // 单号是否从运单池借用（v1.9.101）：借用的单号不联网拉轨迹，避免把别的订单物流填进来
  String shipLogo; // 快递公司官方 logo URL（v1.9.79 起抓包 popupBodyCompony.icon，空=首字色块）
  String shipPhone; // 快递官方客服电话（v1.9.79 起，空=按公司名映射常见客服号）
  String
      logisticsTraces; // 抓包真实全量物流时间线（v1.9.76 起）：JSON 数组 [{"time","tag","text"}] 最新在前，空=本地生成

  // ===== 退款详情·寄回商品卡（3.7 可编辑区域） =====
  String refundSteps; // 步骤条文字（逗号分隔 3 段，空=默认"申请退款,商家处理,退款结束"）
  String pickupCode; // 取件码（空=默认 6033）
  String pickupGuarantee; // 主动保障文案（空=默认）
  String pickupTimeText; // 等待快递员上门时间文案（空=默认）
  String pickupInsuranceText; // 退货宝抵扣文案（空=默认）
  bool showPickupCard; // 是否显示寄回商品卡（退款进行中状态）

  OrderItem({
    required this.imageUrl,
    required this.title,
    required this.configuration,
    this.shopAvatar = '',
    required this.stock,
    required this.price,
    this.originalPrice,
    this.discountLabels = const [],
    this.serviceTags = const [],
    this.taxInfo = '',
    this.quantity = 1,
    this.isSelected = true,
    this.statusTitle = '',
    this.countDown = '',
    this.countDownDeadline = '',
    this.logistics = '',
    this.createTime = '',
    this.payTime = '',
    this.shipTime = '',
    this.showShipTime = true,
    this.address = '',
    this.receiver = '',
    this.phone = '',
    this.isSigned = false,
    this.returnText = '7天无理由退货',
    this.deliveryText = '',
    this.showOnTime = true,
    this.onTimeText = '准时送达',
    this.onTimeStyle = -1,
    this.onTimeText2 = '送货上门',
    this.deliveryPromise = '承诺48小时内发货',
    this.deliveryPromiseSub = '',
    this.showDeliveryPromise = true,
    this.shipPromise = '',
    this.paymentMethod = '微信支付',
    this.orderNo = '',
    this.alipayTradeNo = '',
    this.wechatTradeNo = '',
    this.productTotal = 0,
    this.shopDiscount = 0,
    this.showShopDiscount = true,
    this.platformCoupon = 0,
    this.platformCouponLabel = '满60元可减',
    this.shopDiscountLabel = '超级立减',
    this.showStyleBtn = false,
    this.showPlatformCoupon = true,
    this.payDiscount = 0,
    this.payDiscountLabel = '',
    this.showPayDiscount = false,
    this.coDiscount = 0,
    this.shippingFee = 0,
    this.showShippingFee = false,
    this.taxContent = '价格已含税',
    this.showTax = true,
    this.detailTags = const ['极速退款', '7天无理由'],
    this.tagsForced = false,
    this.giftCount = 0,
    this.giftImage = '',
    this.giftTitle = '',
    this.giftImages = const [],
    this.discountDetails = '',
    this.tmallPoints = 35,
    this.showTmallPoints = false,
    this.showPlatformPriceRow = true,
    this.showCouponPriceRow = true,
    this.showTaxInfoLine = true,
    this.refundStatus = '', // v1.9.86：默认空——只有退款单才有退款状态（原默认"退款成功"会污染普通订单）
    this.refundTitle = '',
    this.refundSubtitle = '',
    this.refundAmount = 0,
    this.refundMethod = '',
    this.refundLogistics = '',
    this.refundApplyTime = '',
    this.refundDoneTime = '',
    this.refundBarStyle = -1,
    this.refundBarBoldText = '',
    this.refundBarGreyText = '',
    this.refundDiscount = 0,
    this.showRefundDiscount = true,
    this.refundNumber = '',
    this.refundReason = '',
    this.isInstantRefund = false,
    this.showInstantRefundBanner = true,
    this.hasFreightInsurance = false,
    this.freightInsuranceAmount = 0,
    this.returnedCoins = 0,
    this.refundInfoCollapsed = true,
    this.showHelpSection = true,
    this.showShipDetailBtn = true,
    this.shipCompany = '',
    this.waybillNo = '',
    this.waybillBorrowed = false,
    this.shipLogo = '',
    this.shipPhone = '',
    this.logisticsTraces = '',
    this.refundSteps = '',
    this.pickupCode = '',
    this.pickupGuarantee = '',
    this.pickupTimeText = '',
    this.pickupInsuranceText = '',
    this.showPickupCard = true,
  });
}

/// 购物车/订单 店铺分组
class ShoppingCartShop {
  String shopName;
  final ShopType shopType;
  final bool hasCoupons;
  final bool hasTmallEasyBuy;
  final String discounts;
  bool isInternational; // 是否国际/海外店
  String shopBadge; // 店铺角标（"国际"/"淘工厂"/"淘宝" 等）
  final List<OrderItem> items;
  bool isSelected;

  // ===== 订单状态字段 =====
  String orderStatus; // 订单状态标签，如"待发货""已发货"
  String orderSubStatus; // 店铺名右侧状态，如"待付款""已发货"
  String orderTotalTip; // 店铺合计提示，如"共1件商品 合计："
  double actualTotal; // 订单实付总额（抓包导入时写入；>0 时列表合计/详情实付款优先用它，因为单价×数量会有分位舍入差）
  int orderBtnStyle; // 交易成功订单底部按钮样式：0评价+加购+再买一单/1闲鱼转卖+评价+加购/2加购+查看物流+评价（-1=按店名随机）
  String
      orderOps; // 抓包真实按钮序列（v1.9.75 起）："再买一单*|加入购物车|评价|查看物流"，*=高亮；非空时卡片按钮照搬它，为空回退 orderBtnStyle 随机
  String shopAvatar; // 抓包真实店铺头像 URL（v1.9.78 起，空=默认红圆图标）
  int shopLineStyle; // 店名下方信息行样式：0星级+粉丝/1 88VIP好评率+平均退款/2 88VIP好评率+客服满意度/3好评率+平均退款/4 90天新增好评+平均退款/5 90天新增好评（-1=按店名随机）

  // ===== 3.4 店铺信息字段 =====
  String shopSubtitle; // 店铺副标题，如"德国直邮 · 保税仓发货 · 正品保障"
  String goodRate; // 好评率
  String csRate; // 客服满意度
  String fansCount; // 粉丝数
  double shopScore; // 店铺评分

  ShoppingCartShop({
    required this.shopName,
    required this.shopType,
    this.hasCoupons = false,
    this.hasTmallEasyBuy = false,
    this.discounts = '',
    this.isInternational = false,
    this.shopBadge = '',
    required this.items,
    this.isSelected = true,
    this.orderStatus = '',
    this.orderSubStatus = '',
    this.orderTotalTip = '',
    this.actualTotal = 0,
    this.orderBtnStyle = -1,
    this.orderOps = '',
    this.shopAvatar = '',
    this.shopLineStyle = -1,
    this.shopSubtitle = '',
    this.goodRate = '99%',
    this.csRate = '96%',
    this.fansCount = '8600',
    this.shopScore = 5.0,
  });
}

// ============================= 消息 =============================

/// 消息会话
class Conversation {
  final String avatar;
  final String title;
  final String description;
  final String createAt;
  final String type;
  final int titleColor;
  final int unReadCount;
  final bool isMute;
  final bool isNetwork;

  const Conversation({
    required this.avatar,
    required this.title,
    required this.description,
    required this.createAt,
    this.type = '',
    this.titleColor = 0xff000000,
    this.unReadCount = 0,
    this.isMute = false,
    this.isNetwork = false,
  });
}

/// 聊天消息
class ChatMessage {
  final String content;
  final bool isMe;
  final String time;

  const ChatMessage({
    required this.content,
    required this.isMe,
    this.time = '',
  });
}

// ============================= 微淘 =============================

/// 微淘帖子
class PostModel {
  final String name;
  final String avatar;
  final String address;
  final String message;
  final List<String> photos;
  final int readCount;
  final int likesCount;
  final int commentsCount;
  final String postTime;
  final bool isLike;

  const PostModel({
    required this.name,
    required this.avatar,
    this.address = '',
    required this.message,
    this.photos = const [],
    this.readCount = 0,
    this.likesCount = 0,
    this.commentsCount = 0,
    this.postTime = '',
    this.isLike = false,
  });
}

// ============================= 独立物流单（v1.9.149） =============================

/// 独立物流单库（v1.9.149）：抓包 JSON 导入时，所有带运单号的物流记录
/// 不论对应订单是否在本地订单列表，都进这个库单独列出（「物流」页）。
/// 与订单解耦：订单卡片可以一条不加，物流单必进库——
/// 解决"抓快递物流只覆盖已填入订单，没导入的订单物流直接丢"的问题。
/// 同一运单号只存一条（按 waybillNo 去重，新抓包轨迹非空即整体刷新）。
class ExpressRecord {
  String waybillNo; // 运单号（去重主键）
  String shipCompany; // 快递公司名，如"顺丰速运"
  String shipLogo; // 快递公司官方 logo URL
  String shipPhone; // 快递官方客服电话
  String logistics; // 最新状态摘要（「派送中 预计今天送达」式短文案）
  String tracesJson; // 全量时间线 JSON：[{"time","tag","text"}] 最新在前
  String orderNo; // 来源淘宝订单号（可能为空）
  String shopName; // 店铺名
  String title; // 商品标题
  String imageUrl; // 商品图 URL/本地路径
  String configuration; // 商品规格
  double price; // 实付单价
  int quantity; // 数量
  String statusTitle; // 抓包订单状态（已发货/交易成功/…），物流页大状态兜底用
  String createTime; // 订单创建时间
  String updatedAt; // 本条记录写入/更新时间（ISO8601，排序兜底）

  ExpressRecord({
    required this.waybillNo,
    this.shipCompany = '',
    this.shipLogo = '',
    this.shipPhone = '',
    this.logistics = '',
    this.tracesJson = '',
    this.orderNo = '',
    this.shopName = '',
    this.title = '',
    this.imageUrl = '',
    this.configuration = '',
    this.price = 0,
    this.quantity = 1,
    this.statusTitle = '',
    this.createTime = '',
    String? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now().toIso8601String();

  /// 从抓包订单商品行提取物流单（一个订单多个商品行共享订单级运单号，
  /// 上游按 waybillNo 去重后只留一条）
  factory ExpressRecord.fromOrderItem(OrderItem it,
      {required String shopName}) {
    return ExpressRecord(
      waybillNo: it.waybillNo.trim(),
      shipCompany: it.shipCompany,
      shipLogo: it.shipLogo,
      shipPhone: it.shipPhone,
      logistics: it.logistics,
      tracesJson: it.logisticsTraces,
      orderNo: it.orderNo,
      shopName: shopName,
      title: it.title,
      imageUrl: it.imageUrl,
      configuration: it.configuration,
      price: it.price,
      quantity: it.quantity,
      statusTitle: it.statusTitle,
      createTime: it.createTime,
    );
  }

  /// 转成合成 OrderItem 供物流详情页直接复用（不进订单列表、不落订单存储；
  /// 详情页在 express 模式下的所有改动走 CartProvider.updateExpressRecord）
  OrderItem toOrderItem() {
    return OrderItem(
      imageUrl: imageUrl,
      title: title,
      configuration: configuration,
      stock: 99,
      price: price,
      quantity: quantity,
      statusTitle: statusTitle,
      logistics: logistics,
      createTime: createTime,
      payTime: createTime,
      shipTime: shipTimeFromTraces ?? createTime,
      orderNo: orderNo,
      productTotal: price * quantity,
      shipCompany: shipCompany,
      waybillNo: waybillNo,
      shipLogo: shipLogo,
      shipPhone: shipPhone,
      logisticsTraces: tracesJson,
    );
  }

  /// 从时间线首条（最新）推发货时间——物流页倒计时兜底用
  String? get shipTimeFromTraces {
    final t = latestTraceTime;
    return t == null ? null : _fmt(t);
  }

  factory ExpressRecord.fromJson(Map<String, dynamic> j) {
    return ExpressRecord(
      waybillNo: j['waybillNo'] ?? '',
      shipCompany: j['shipCompany'] ?? '',
      shipLogo: j['shipLogo'] ?? '',
      shipPhone: j['shipPhone'] ?? '',
      logistics: j['logistics'] ?? '',
      tracesJson: j['tracesJson'] ?? '',
      orderNo: j['orderNo'] ?? '',
      shopName: j['shopName'] ?? '',
      title: j['title'] ?? '',
      imageUrl: j['imageUrl'] ?? '',
      configuration: j['configuration'] ?? '',
      price: (j['price'] as num?)?.toDouble() ?? 0,
      quantity: j['quantity'] ?? 1,
      statusTitle: j['statusTitle'] ?? '',
      createTime: j['createTime'] ?? '',
      updatedAt: j['updatedAt'],
    );
  }

  Map<String, dynamic> toJson() => {
        'waybillNo': waybillNo,
        'shipCompany': shipCompany,
        'shipLogo': shipLogo,
        'shipPhone': shipPhone,
        'logistics': logistics,
        'tracesJson': tracesJson,
        'orderNo': orderNo,
        'shopName': shopName,
        'title': title,
        'imageUrl': imageUrl,
        'configuration': configuration,
        'price': price,
        'quantity': quantity,
        'statusTitle': statusTitle,
        'createTime': createTime,
        'updatedAt': updatedAt,
      };

  ExpressRecord copyWith({
    String? shipCompany,
    String? shipLogo,
    String? shipPhone,
    String? logistics,
    String? tracesJson,
    String? orderNo,
    String? shopName,
    String? title,
    String? imageUrl,
    String? configuration,
    double? price,
    int? quantity,
    String? statusTitle,
  }) {
    return ExpressRecord(
      waybillNo: waybillNo,
      shipCompany: shipCompany ?? this.shipCompany,
      shipLogo: shipLogo ?? this.shipLogo,
      shipPhone: shipPhone ?? this.shipPhone,
      logistics: logistics ?? this.logistics,
      tracesJson: tracesJson ?? this.tracesJson,
      orderNo: orderNo ?? this.orderNo,
      shopName: shopName ?? this.shopName,
      title: title ?? this.title,
      imageUrl: imageUrl ?? this.imageUrl,
      configuration: configuration ?? this.configuration,
      price: price ?? this.price,
      quantity: quantity ?? this.quantity,
      statusTitle: statusTitle ?? this.statusTitle,
      createTime: createTime,
      updatedAt: DateTime.now().toIso8601String(),
    );
  }

  /// 最新轨迹时间（列表排序主依据）：解析 tracesJson 首条 time；空回退 null
  DateTime? get latestTraceTime {
    if (tracesJson.isEmpty) return null;
    try {
      final list = (jsonDecode(tracesJson) as List?) ?? const [];
      for (final e in list) {
        if (e is! Map) continue;
        final s = (e['time'] ?? '').toString();
        final t = DateTime.tryParse(s.replaceAll(' ', 'T'));
        if (t != null) return t;
      }
    } catch (_) {}
    return null;
  }

  /// 时间线里时间格式与抓包一致："MM-dd HH:mm"
  static String _fmt(DateTime t) =>
      '${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')} '
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}
