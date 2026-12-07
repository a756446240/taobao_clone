import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../data/cart_generator.dart';
import '../models/models.dart';
import '../utils/doc_paths.dart';

/// 本地持久化：保存订单/资料到 SharedPreferences
/// 退出 App 后再次进入依然保留用户之前的修改
class PersistenceService {
  PersistenceService._();

  /// v1.9.143：物流轨迹归一化——抓包脚本对无物流的订单会写 '[]'，
  /// 字符串非空会导致覆盖弹窗/快递库混入"无单号空条目"，统一归 ''。
  static String _normTraces(dynamic raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty) return '';
    try {
      if ((jsonDecode(s) as List).isEmpty) return '';
    } catch (_) {
      return '';
    }
    return s;
  }

  static const _kShops = 'persisted_shops_v1';
  static const _kProfile = 'persisted_profile_v1';
  static const _kDeletedTitle = 'persisted_deleted_titles_v1';
  static const _kOrderSort = 'persisted_order_sort_v1';
  static const _kPresetVersion = 'imported_preset_version_v1';
  static const _kDeletedTradeNos = 'persisted_deleted_trade_nos_v1';

  /// v1.9.166：订单回收站（删除订单时存整单快照，可一键恢复）
  static const _kRecycleBin = 'persisted_recycle_bin_v1';

  /// v1.9.149：独立物流单库（与订单解耦，抓包物流单必进库）
  static const _kExpress = 'standalone_express_v1';

  static Future<List<ShoppingCartShop>> loadRecycleBin() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kRecycleBin);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list.map((e) => _shopFromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> saveRecycleBin(List<ShoppingCartShop> bin) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _kRecycleBin, jsonEncode(bin.map(_shopToJson).toList()));
  }

  static Future<List<ExpressRecord>> loadExpressRecords() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kExpress);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) => ExpressRecord.fromJson(e as Map<String, dynamic>))
          .where((r) => r.waybillNo.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<void> saveExpressRecords(List<ExpressRecord> records) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _kExpress, jsonEncode(records.map((e) => e.toJson()).toList()));
  }

  static Future<List<ShoppingCartShop>?> loadShops() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kShops);
    if (raw == null || raw.isEmpty) return null;
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list.map((e) => _shopFromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveShops(List<ShoppingCartShop> shops) async {
    final prefs = await SharedPreferences.getInstance();
    final list = shops.map(_shopToJson).toList();
    await prefs.setString(_kShops, jsonEncode(list));
  }

  static Future<Map<String, String>?> loadProfile() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kProfile);
    if (raw == null || raw.isEmpty) return null;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      return m.map((k, v) => MapEntry(k, v.toString()));
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveProfile({
    required String avatar,
    required String nickname,
    required String level,
    required String slogan,
    required String address,
    String headerBg = '',
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kProfile,
      jsonEncode({
        'avatar': avatar,
        'nickname': nickname,
        'level': level,
        'slogan': slogan,
        'address': address,
        'headerBg': headerBg,
      }),
    );
  }

  static Future<List<String>> loadDeletedTitles() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_kDeletedTitle) ?? const [];
  }

  static Future<void> saveDeletedTitles(List<String> titles) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kDeletedTitle, titles);
  }

  /// 已删除订单号黑名单：用户删掉的订单，淘宝同步导入时永久跳过（防止复活）
  static Future<List<String>> loadDeletedTradeNos() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getStringList(_kDeletedTradeNos) ?? const [];
  }

  static Future<void> saveDeletedTradeNos(List<String> nos) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kDeletedTradeNos, nos);
  }

  static Future<bool> loadOrderSort() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_kOrderSort) ?? true;
  }

  static Future<void> saveOrderSort(bool byCreateTime) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kOrderSort, byCreateTime);
  }

  /// 已导入的预置订单数据版本（用于增量合并，避免重复导入/用户删除后复活）
  static Future<int> loadImportedPresetVersion() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_kPresetVersion) ?? 0;
  }

  static Future<void> saveImportedPresetVersion(int version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kPresetVersion, version);
  }

  // ============ 序列化 ============

  static Map<String, dynamic> _itemToJson(OrderItem item) {
    return {
      'imageUrl': item.imageUrl,
      'shopAvatar': item.shopAvatar,
      'title': item.title,
      'configuration': item.configuration,
      'stock': item.stock,
      'price': item.price,
      'originalPrice': item.originalPrice,
      'discountLabels': item.discountLabels,
      'serviceTags': item.serviceTags,
      'taxInfo': item.taxInfo,
      'quantity': item.quantity,
      'isSelected': item.isSelected,
      'statusTitle': item.statusTitle,
      'countDown': item.countDown,
      'countDownDeadline': item.countDownDeadline,
      'logistics': item.logistics,
      'createTime': item.createTime,
      'payTime': item.payTime,
      'shipTime': item.shipTime,
      'showShipTime': item.showShipTime,
      'address': item.address,
      'receiver': item.receiver,
      'phone': item.phone,
      'isSigned': item.isSigned,
      'returnText': item.returnText,
      'deliveryText': item.deliveryText,
      'showOnTime': item.showOnTime,
      'onTimeText': item.onTimeText,
      'onTimeStyle': item.onTimeStyle,
      'onTimeText2': item.onTimeText2,
      'deliveryPromise': item.deliveryPromise,
      'deliveryPromiseSub': item.deliveryPromiseSub,
      'showDeliveryPromise': item.showDeliveryPromise,
      'shipPromise': item.shipPromise,
      'paymentMethod': item.paymentMethod,
      'orderNo': item.orderNo,
      'alipayTradeNo': item.alipayTradeNo,
      'wechatTradeNo': item.wechatTradeNo,
      'productTotal': item.productTotal,
      'shopDiscount': item.shopDiscount,
      'showShopDiscount': item.showShopDiscount,
      'platformCoupon': item.platformCoupon,
      'platformCouponLabel': item.platformCouponLabel,
      'shopDiscountLabel': item.shopDiscountLabel,
      'showStyleBtn': item.showStyleBtn,
      'showPlatformCoupon': item.showPlatformCoupon,
      'payDiscount': item.payDiscount,
      'payDiscountLabel': item.payDiscountLabel,
      'showPayDiscount': item.showPayDiscount,
      'coDiscount': item.coDiscount,
      'shippingFee': item.shippingFee,
      'showShippingFee': item.showShippingFee,
      'taxContent': item.taxContent,
      'showTax': item.showTax,
      'giftCount': item.giftCount,
      'giftImage': item.giftImage,
      'giftTitle': item.giftTitle,
      'giftImages': item.giftImages,
      'discountDetails': item.discountDetails,
      'detailTags': item.detailTags,
      'tagsForced': item.tagsForced,
      'tmallPoints': item.tmallPoints,
      'showTmallPoints': item.showTmallPoints,
      'showPlatformPriceRow': item.showPlatformPriceRow,
      'showCouponPriceRow': item.showCouponPriceRow,
      'showTaxInfoLine': item.showTaxInfoLine,
      'refundStatus': item.refundStatus,
      'refundTitle': item.refundTitle,
      'refundSubtitle': item.refundSubtitle,
      'refundAmount': item.refundAmount,
      'refundMethod': item.refundMethod,
      'refundLogistics': item.refundLogistics,
      'refundReason': item.refundReason,
      'refundNumber': item.refundNumber,
      'isInstantRefund': item.isInstantRefund,
      'showInstantRefundBanner': item.showInstantRefundBanner,
      'hasFreightInsurance': item.hasFreightInsurance,
      'freightInsuranceAmount': item.freightInsuranceAmount,
      'returnedCoins': item.returnedCoins,
      'refundInfoCollapsed': item.refundInfoCollapsed,
      'showHelpSection': item.showHelpSection,
      'showShipDetailBtn': item.showShipDetailBtn,
      'refundApplyTime': item.refundApplyTime,
      'refundDoneTime': item.refundDoneTime,
      'refundBarStyle': item.refundBarStyle,
      'refundBarBoldText': item.refundBarBoldText,
      'refundBarGreyText': item.refundBarGreyText,
      'refundDiscount': item.refundDiscount,
      'showRefundDiscount': item.showRefundDiscount,
      'shipCompany': item.shipCompany,
      'waybillNo': item.waybillNo,
      'waybillBorrowed': item.waybillBorrowed,
      'shipLogo': item.shipLogo,
      'shipPhone': item.shipPhone,
      'logisticsTraces': item.logisticsTraces,
      'refundSteps': item.refundSteps,
      'pickupCode': item.pickupCode,
      'pickupGuarantee': item.pickupGuarantee,
      'pickupTimeText': item.pickupTimeText,
      'pickupInsuranceText': item.pickupInsuranceText,
      'showPickupCard': item.showPickupCard,
    };
  }

  static OrderItem _itemFromJson(Map<String, dynamic> j) {
    return OrderItem(
      // v1.9.102：本地图片路径统一转相对 Documents 存储（自签重装不丢图）
      imageUrl: DocPaths.relativize(j['imageUrl'] ?? ''),
      shopAvatar: DocPaths.relativize(j['shopAvatar'] ?? ''),
      title: j['title'] ?? '',
      configuration: j['configuration'] ?? '',
      stock: j['stock'] ?? 0,
      price: (j['price'] as num?)?.toDouble() ?? 0,
      originalPrice: (j['originalPrice'] as num?)?.toDouble(),
      discountLabels:
          (j['discountLabels'] as List?)?.map((e) => e.toString()).toList() ??
              const [],
      serviceTags:
          (j['serviceTags'] as List?)?.map((e) => e.toString()).toList() ??
              const [],
      taxInfo: j['taxInfo'] ?? '',
      quantity: j['quantity'] ?? 1,
      isSelected: j['isSelected'] ?? true,
      statusTitle: j['statusTitle'] ?? '',
      countDown: j['countDown'] ?? '',
      countDownDeadline: j['countDownDeadline'] ?? '',
      logistics: j['logistics'] ?? '',
      createTime: j['createTime'] ?? '',
      payTime: j['payTime'] ?? '',
      shipTime: j['shipTime'] ?? '',
      showShipTime: j['showShipTime'] ?? true,
      address: j['address'] ?? '',
      receiver: j['receiver'] ?? '',
      phone: j['phone'] ?? '',
      isSigned: j['isSigned'] ?? false,
      returnText: j['returnText'] ?? '7天无理由退货',
      deliveryText: j['deliveryText'] ?? '',
      showOnTime: j['showOnTime'] ?? true,
      onTimeText: j['onTimeText'] ?? '准时送达',
      onTimeStyle: j['onTimeStyle'] ?? -1,
      onTimeText2: j['onTimeText2'] ?? '送货上门',
      deliveryPromise: j['deliveryPromise'] ?? '承诺48小时内发货',
      deliveryPromiseSub: j['deliveryPromiseSub'] ?? '',
      showDeliveryPromise: j['showDeliveryPromise'] ?? true,
      shipPromise: j['shipPromise'] ?? '',
      paymentMethod: j['paymentMethod'] ?? '微信支付',
      orderNo: j['orderNo'] ?? '',
      alipayTradeNo: j['alipayTradeNo'] ?? '',
      wechatTradeNo: j['wechatTradeNo'] ?? '',
      productTotal: (j['productTotal'] as num?)?.toDouble() ?? 0,
      shopDiscount: (j['shopDiscount'] as num?)?.toDouble() ?? 0,
      showShopDiscount: j['showShopDiscount'] ?? true,
      platformCoupon: (j['platformCoupon'] as num?)?.toDouble() ?? 0,
      platformCouponLabel: j['platformCouponLabel'] ?? '满60元可减',
      shopDiscountLabel: j['shopDiscountLabel'] ?? '超级立减',
      showStyleBtn: j['showStyleBtn'] ?? false,
      showPlatformCoupon: j['showPlatformCoupon'] ?? true,
      payDiscount: (j['payDiscount'] as num?)?.toDouble() ?? 0,
      payDiscountLabel: j['payDiscountLabel'] ?? '',
      showPayDiscount: j['showPayDiscount'] ?? false,
      coDiscount: (j['coDiscount'] as num?)?.toDouble() ?? 0,
      shippingFee: (j['shippingFee'] as num?)?.toDouble() ?? 0,
      showShippingFee: j['showShippingFee'] ?? false,
      taxContent: j['taxContent'] ?? '价格已含税',
      showTax: j['showTax'] ?? true,
      giftCount: j['giftCount'] ?? 0,
      giftImage: DocPaths.relativize(j['giftImage'] ?? ''),
      giftTitle: j['giftTitle'] ?? '',
      giftImages: (j['giftImages'] as List?)
              ?.map((e) => DocPaths.relativize(e.toString()))
              .toList() ??
          const [],
      discountDetails: j['discountDetails'] ?? '',
      detailTags:
          (j['detailTags'] as List?)?.map((e) => e.toString()).toList() ??
              const ['极速退款', '7天无理由'],
      tagsForced: j['tagsForced'] ?? false,
      tmallPoints: j['tmallPoints'] ?? 0,
      showTmallPoints: j['showTmallPoints'] ?? false,
      showPlatformPriceRow: j['showPlatformPriceRow'] ?? true,
      showCouponPriceRow: j['showCouponPriceRow'] ?? true,
      showTaxInfoLine: j['showTaxInfoLine'] ?? true,
      refundStatus: j['refundStatus'] ?? '',
      refundTitle: j['refundTitle'] ?? '',
      refundSubtitle: j['refundSubtitle'] ?? '',
      refundAmount: (j['refundAmount'] as num?)?.toDouble() ?? 0,
      refundMethod: j['refundMethod'] ?? '',
      refundLogistics: j['refundLogistics'] ?? '',
      refundReason: j['refundReason'] ?? '',
      refundNumber: j['refundNumber'] ?? '',
      isInstantRefund: j['isInstantRefund'] ?? false,
      showInstantRefundBanner: j['showInstantRefundBanner'] ?? true,
      hasFreightInsurance: j['hasFreightInsurance'] ?? false,
      freightInsuranceAmount:
          (j['freightInsuranceAmount'] as num?)?.toDouble() ?? 0,
      returnedCoins: j['returnedCoins'] ?? 0,
      refundInfoCollapsed: j['refundInfoCollapsed'] ?? true,
      showHelpSection: j['showHelpSection'] ?? true,
      showShipDetailBtn: j['showShipDetailBtn'] ?? true,
      refundApplyTime: j['refundApplyTime'] ?? '',
      refundDoneTime: j['refundDoneTime'] ?? '',
      refundBarStyle: j['refundBarStyle'] ?? -1,
      refundBarBoldText: j['refundBarBoldText'] ?? '',
      refundBarGreyText: j['refundBarGreyText'] ?? '',
      refundDiscount: (j['refundDiscount'] as num?)?.toDouble() ?? 0,
      showRefundDiscount: j['showRefundDiscount'] ?? true,
      shipCompany: j['shipCompany'] ?? '',
      waybillNo: j['waybillNo'] ?? '',
      waybillBorrowed: j['waybillBorrowed'] ?? false,
      shipLogo: j['shipLogo'] ?? '',
      shipPhone: j['shipPhone'] ?? '',
      logisticsTraces: _normTraces(j['logisticsTraces']),
      refundSteps: j['refundSteps'] ?? '',
      pickupCode: j['pickupCode'] ?? '',
      pickupGuarantee: j['pickupGuarantee'] ?? '',
      pickupTimeText: j['pickupTimeText'] ?? '',
      pickupInsuranceText: j['pickupInsuranceText'] ?? '',
      showPickupCard: j['showPickupCard'] ?? true,
    );
  }

  static Map<String, dynamic> _shopToJson(ShoppingCartShop shop) {
    return {
      'shopName': shop.shopName,
      'shopType': shop.shopType.index,
      'hasCoupons': shop.hasCoupons,
      'hasTmallEasyBuy': shop.hasTmallEasyBuy,
      'discounts': shop.discounts,
      'isInternational': shop.isInternational,
      'shopBadge': shop.shopBadge,
      'isSelected': shop.isSelected,
      'orderStatus': shop.orderStatus,
      'orderSubStatus': shop.orderSubStatus,
      'orderTotalTip': shop.orderTotalTip,
      'actualTotal': shop.actualTotal,
      'orderBtnStyle': shop.orderBtnStyle,
      'orderOps': shop.orderOps,
      'shopAvatar': shop.shopAvatar,
      'shopLineStyle': shop.shopLineStyle,
      'shopSubtitle': shop.shopSubtitle,
      'goodRate': shop.goodRate,
      'csRate': shop.csRate,
      'fansCount': shop.fansCount,
      'shopScore': shop.shopScore,
      'items': shop.items.map(_itemToJson).toList(),
    };
  }

  static ShoppingCartShop _shopFromJson(Map<String, dynamic> j) {
    final items = (j['items'] as List?)
            ?.map((e) => _itemFromJson(e as Map<String, dynamic>))
            .toList() ??
        <OrderItem>[];
    return ShoppingCartShop(
      shopName: j['shopName'] ?? '',
      shopType: (j['shopType'] == 1) ? ShopType.taoBao : ShopType.tianMao,
      hasCoupons: j['hasCoupons'] ?? false,
      hasTmallEasyBuy: j['hasTmallEasyBuy'] ?? false,
      discounts: j['discounts'] ?? '',
      isInternational: j['isInternational'] ?? false,
      shopBadge: j['shopBadge'] ?? '',
      items: items,
      isSelected: j['isSelected'] ?? true,
      orderStatus: j['orderStatus'] ?? '',
      orderSubStatus: j['orderSubStatus'] ?? '',
      orderTotalTip: j['orderTotalTip'] ?? '',
      actualTotal: (j['actualTotal'] as num?)?.toDouble() ?? 0,
      orderBtnStyle: j['orderBtnStyle'] ?? -1,
      orderOps: j['orderOps'] ?? '',
      shopAvatar: j['shopAvatar'] ?? '',
      shopLineStyle: j['shopLineStyle'] ?? -1,
      shopSubtitle: j['shopSubtitle'] ?? '',
      goodRate: j['goodRate'] ?? '99%',
      csRate: j['csRate'] ?? '96%',
      fansCount: j['fansCount'] ?? '8600',
      shopScore: (j['shopScore'] as num?)?.toDouble() ?? 5.0,
    );
  }

  /// 首次启动时生成默认订单
  static List<ShoppingCartShop> generateDefault() {
    return CartGenerator.generate(count: 4);
  }

  /// 公开的店铺 JSON 解析（供预置订单加载器复用）
  static ShoppingCartShop shopFromJson(Map<String, dynamic> j) =>
      _shopFromJson(j);

  /// 公开的店铺序列化（v1.9.96 备份导出用：与 _shopFromJson 对称，
  /// 导出的 JSON 可直接走同步导入恢复）
  static Map<String, dynamic> shopToJson(ShoppingCartShop shop) =>
      _shopToJson(shop);
}
