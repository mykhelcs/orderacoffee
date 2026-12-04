import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:orderacoffee/core/errors/failures.dart';
import 'cart_line.dart';

/// Standard delivery fee in PHP (waived for subtotals >= kFreeDeliveryThreshold).
const double kStandardDeliveryFee = 45.0;
const double kFreeDeliveryThreshold = 500.0;
const double kLoyaltyRewardDiscount = 140.0;

enum OrderStatus {
  received('received'),
  preparing('preparing'),
  ready('ready'),
  outForDelivery('out_for_delivery'),
  completed('completed'),
  cancelled('cancelled');

  const OrderStatus(this.value);
  final String value;

  static OrderStatus fromString(String val) {
    final normalized = val.trim().toLowerCase().replaceAll(' ', '_');
    return OrderStatus.values.firstWhere(
      (s) =>
          s.value.toLowerCase() == normalized ||
          s.name.toLowerCase() == val.trim().toLowerCase(),
      orElse: () => OrderStatus.received,
    );
  }
}

enum OrderType {
  pickup('pickup'),
  dineIn('dine-in'),
  delivery('delivery');

  const OrderType(this.value);
  final String value;

  static OrderType fromString(String val) {
    return OrderType.values.firstWhere(
      (t) =>
          t.value.toLowerCase() == val.toLowerCase() ||
          t.name.toLowerCase() == val.toLowerCase(),
      orElse: () => OrderType.pickup,
    );
  }
}

enum PaymentMethod {
  cash('cash'),
  stripe('stripe'),
  // Legacy PayMongo / counter values kept for historical Firestore order deserialization.
  counter('counter'),
  gcash('gcash'),
  maya('maya'),
  card('card');

  const PaymentMethod(this.value);
  final String value;

  bool get isStripe => this == PaymentMethod.stripe;

  bool get isPayMongo =>
      this == PaymentMethod.gcash ||
      this == PaymentMethod.maya ||
      this == PaymentMethod.card;

  bool get isOnlinePayment => isStripe || isPayMongo;

  String get label => switch (this) {
        PaymentMethod.cash => 'Cash on delivery',
        PaymentMethod.stripe => 'Card',
        PaymentMethod.counter => 'Pay at counter',
        PaymentMethod.gcash => 'GCash',
        PaymentMethod.maya => 'Maya',
        PaymentMethod.card => 'Card',
      };

  String get paymongoMethodType => switch (this) {
        PaymentMethod.gcash => 'gcash',
        PaymentMethod.maya => 'paymaya',
        PaymentMethod.card => 'card',
        _ => 'card',
      };

  static PaymentMethod fromString(String val) {
    final lower = val.toLowerCase();
    if (lower == 'paymaya') return PaymentMethod.maya;
    return PaymentMethod.values.firstWhere(
      (p) => p.value.toLowerCase() == lower || p.name.toLowerCase() == lower,
      orElse: () => PaymentMethod.stripe,
    );
  }
}

enum PaymentStatus {
  unpaid('unpaid'),
  pending('pending'),
  paid('paid'),
  failed('failed'),
  refunded('refunded');

  const PaymentStatus(this.value);
  final String value;

  static PaymentStatus fromString(String val) {
    return PaymentStatus.values.firstWhere(
      (s) =>
          s.value.toLowerCase() == val.toLowerCase() ||
          s.name.toLowerCase() == val.toLowerCase(),
      orElse: () => PaymentStatus.unpaid,
    );
  }
}

enum RefundStatus {
  none('none'),
  pending('pending'),
  refunded('refunded'),
  failed('failed');

  const RefundStatus(this.value);
  final String value;

  static RefundStatus fromString(String? val) {
    if (val == null || val.trim().isEmpty) return RefundStatus.none;
    return RefundStatus.values.firstWhere(
      (s) =>
          s.value.toLowerCase() == val.trim().toLowerCase() ||
          s.name.toLowerCase() == val.trim().toLowerCase(),
      orElse: () => RefundStatus.none,
    );
  }
}

class OrderItem {
  const OrderItem({
    required this.itemId,
    required this.name,
    this.customizations = const {},
    required this.qty,
    required this.unitPrice,
    this.note = '',
  });

  final String itemId;
  final String name;
  final Map<String, dynamic> customizations;
  final int qty;
  final double unitPrice;
  final String note;

  double get total => unitPrice * qty;

  /// Human-readable summary of size, milk, shots, sugar, ice, and add-ons for barista/customer display.
  String get customizationSummary {
    if (customizations.isEmpty) return '';
    try {
      final parsed = CartCustomizations.fromMap(customizations);
      final summary = parsed.formatSummary(includeDefaultShots: true);
      if (summary.isNotEmpty) return summary;
    } catch (_) {}

    return customizations.values
        .where((v) => v != null && v.toString().isNotEmpty)
        .map((v) {
          if (v is Map) return (v['label'] ?? '').toString();
          if (v is List) {
            return v
                .map((e) => e is Map ? (e['label'] ?? '').toString() : e.toString())
                .where((s) => s.isNotEmpty)
                .join(', ');
          }
          return v.toString();
        })
        .where((s) => s.isNotEmpty)
        .join(' • ');
  }

  factory OrderItem.fromMap(Map<String, dynamic> map) {
    return OrderItem(
      itemId: map['itemId'] as String? ?? '',
      name: map['name'] as String? ?? '',
      customizations: map['customizations'] is Map
          ? Map<String, dynamic>.from(map['customizations'] as Map)
          : {},
      qty: (map['qty'] as num?)?.toInt() ?? 1,
      unitPrice: (map['unitPrice'] as num?)?.toDouble() ?? 0.0,
      note: map['note'] as String? ?? '',
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'itemId': itemId,
      'name': name,
      'customizations': customizations,
      'qty': qty,
      'unitPrice': unitPrice,
      'note': note,
    };
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OrderItem &&
          runtimeType == other.runtimeType &&
          itemId == other.itemId &&
          name == other.name &&
          qty == other.qty &&
          unitPrice == other.unitPrice;

  @override
  int get hashCode => Object.hash(itemId, name, qty, unitPrice);
}

class OrderDraft {
  const OrderDraft({
    required this.userId,
    required this.userName,
    this.userEmail,
    this.customerPhone,
    this.customerBackupPhone,
    required this.items,
    required this.type,
    this.tableNo,
    this.address,
    this.payment = PaymentMethod.counter,
    this.paymentStatus = PaymentStatus.unpaid,
    this.note,
    double? subtotal,
    this.deliveryFee = 0.0,
    this.discount = 0.0,
    this.rewardCode,
    this.paymongoCheckoutId,
    this.paymongoCheckoutUrl,
    this.paymongoPaymentId,
    this.stripePaymentIntentId,
    this.stripePaymentId,
    this.stripePaymentMethodId,
    this.stripePaymentFailureReason,
    this.paidAt,
    this.branchId,
    this.branchName,
    this.branchLat,
    this.branchLng,
    this.deliveryLat,
    this.deliveryLng,
    this.deliveryPoolOpen = false,
    this.riderLat,
    this.riderLng,
    this.driverId,
    this.driverName,
    this.driverPhone,
    this.driverStatus,
    this.stampEarned = false,
    this.tableReleased = false,
    this.pickupTime,
    this.serveware,
    this.estimatedDistanceKm,
    this.estimatedPrepMinutes,
    this.estimatedTravelMinutes,
    this.estimatedTotalMinutes,
    this.estimatedDeliveryAt,
  }) : _explicitSubtotal = subtotal;

  final String userId;
  final String userName;
  final String? userEmail;
  final String? customerPhone;
  final String? customerBackupPhone;
  final List<OrderItem> items;
  final OrderType type;
  final String? tableNo;
  final String? address;
  final PaymentMethod payment;
  final PaymentStatus paymentStatus;
  final String? note;
  final double? _explicitSubtotal;
  final double deliveryFee;
  final double discount;
  final String? rewardCode;
  final String? paymongoCheckoutId;
  final String? paymongoCheckoutUrl;
  final String? paymongoPaymentId;
  final String? stripePaymentIntentId;
  final String? stripePaymentId;
  final String? stripePaymentMethodId;
  final String? stripePaymentFailureReason;
  final DateTime? paidAt;
  final String? branchId;
  final String? branchName;
  final double? branchLat;
  final double? branchLng;
  final double? deliveryLat;
  final double? deliveryLng;
  final bool deliveryPoolOpen;
  final double? riderLat;
  final double? riderLng;
  final String? driverId;
  final String? driverName;
  final String? driverPhone;
  final String? driverStatus;
  final bool stampEarned;
  final bool tableReleased;
  final String? pickupTime;
  final String? serveware;
  final double? estimatedDistanceKm;
  final int? estimatedPrepMinutes;
  final int? estimatedTravelMinutes;
  final int? estimatedTotalMinutes;
  final DateTime? estimatedDeliveryAt;

  /// Computes standard delivery fee: ₱ 45 for delivery under ₱ 500, free otherwise.
  static double computeDeliveryFee(OrderType type, double subtotal) {
    if (type != OrderType.delivery) return 0.0;
    if (subtotal <= 0) return 0.0;
    return subtotal >= kFreeDeliveryThreshold ? 0.0 : kStandardDeliveryFee;
  }

  double get subtotal =>
      _explicitSubtotal ?? items.fold(0.0, (acc, item) => acc + item.total);

  double get total {
    final raw = subtotal + deliveryFee - discount;
    return raw < 0.0 ? 0.0 : raw;
  }

  void validate() {
    if (items.isEmpty) {
      throw const ValidationFailure('Order must contain at least one item');
    }
    for (final item in items) {
      if (item.qty <= 0) {
        throw ValidationFailure(
            'Item quantity must be greater than zero for ${item.name}');
      }
    }
    if (type == OrderType.dineIn &&
        (tableNo == null || tableNo!.trim().isEmpty)) {
      throw const ValidationFailure(
          'Table number is required for dine-in orders');
    }
    if (type == OrderType.delivery &&
        (address == null || address!.trim().isEmpty)) {
      throw const ValidationFailure(
          'Delivery address is required for delivery orders');
    }
  }

  Map<String, dynamic> toMap() {
    return {
      'userId': userId,
      'userName': userName,
      if (userEmail != null && userEmail!.isNotEmpty) 'userEmail': userEmail,
      if (customerPhone != null && customerPhone!.trim().isNotEmpty)
        'customerPhone': customerPhone!.trim(),
      if (customerBackupPhone != null && customerBackupPhone!.trim().isNotEmpty)
        'customerBackupPhone': customerBackupPhone!.trim(),
      'items': items.map((i) => i.toMap()).toList(),
      'subtotal': subtotal,
      'deliveryFee': deliveryFee,
      'discount': discount,
      if (rewardCode != null && rewardCode!.isNotEmpty)
        'rewardCode': rewardCode,
      'total': total,
      'type': type.value,
      if (tableNo != null) 'tableNo': tableNo,
      if (address != null) 'address': address,
      'payment': payment.value,
      'paymentStatus': paymentStatus.value,
      'status': OrderStatus.received.name,
      if (note != null && note!.isNotEmpty) 'note': note,
      if (paymongoCheckoutId != null)
        'paymongoCheckoutId': paymongoCheckoutId,
      if (paymongoCheckoutUrl != null)
        'paymongoCheckoutUrl': paymongoCheckoutUrl,
      if (paymongoPaymentId != null) 'paymongoPaymentId': paymongoPaymentId,
      if (stripePaymentIntentId != null)
        'stripePaymentIntentId': stripePaymentIntentId,
      if (stripePaymentId != null) 'stripePaymentId': stripePaymentId,
      if (stripePaymentMethodId != null)
        'stripePaymentMethodId': stripePaymentMethodId,
      if (stripePaymentFailureReason != null)
        'stripePaymentFailureReason': stripePaymentFailureReason,
      if (paidAt != null) 'paidAt': Timestamp.fromDate(paidAt!),
      if (branchId != null) 'branchId': branchId,
      if (branchName != null) 'branchName': branchName,
      if (branchLat != null) 'branchLat': branchLat,
      if (branchLng != null) 'branchLng': branchLng,
      if (deliveryLat != null) 'deliveryLat': deliveryLat,
      if (deliveryLng != null) 'deliveryLng': deliveryLng,
      'deliveryPoolOpen': deliveryPoolOpen,
      if (riderLat != null) 'riderLat': riderLat,
      if (riderLng != null) 'riderLng': riderLng,
      if (driverId != null) 'driverId': driverId,
      if (driverName != null) 'driverName': driverName,
      if (driverPhone != null) 'driverPhone': driverPhone,
      if (driverStatus != null) 'driverStatus': driverStatus,
      'stampEarned': stampEarned,
      'tableReleased': tableReleased,
      if (pickupTime != null && pickupTime!.isNotEmpty) 'pickupTime': pickupTime,
      if (serveware != null && serveware!.isNotEmpty) 'serveware': serveware,
      if (estimatedDistanceKm != null)
        'estimatedDistanceKm': estimatedDistanceKm,
      if (estimatedPrepMinutes != null)
        'estimatedPrepMinutes': estimatedPrepMinutes,
      if (estimatedTravelMinutes != null)
        'estimatedTravelMinutes': estimatedTravelMinutes,
      if (estimatedTotalMinutes != null)
        'estimatedTotalMinutes': estimatedTotalMinutes,
      if (estimatedDeliveryAt != null)
        'estimatedDeliveryAt': Timestamp.fromDate(estimatedDeliveryAt!),
    };
  }
}

class Order {
  const Order({
    required this.id,
    required this.userId,
    required this.userName,
    this.userEmail,
    this.customerPhone,
    this.customerBackupPhone,
    required this.items,
    required this.total,
    required this.type,
    this.tableNo,
    this.address,
    required this.payment,
    this.paymentStatus = PaymentStatus.unpaid,
    required this.status,
    this.note,
    this.subtotal,
    this.deliveryFee = 0.0,
    this.discount = 0.0,
    this.rewardCode,
    this.paymongoCheckoutId,
    this.paymongoCheckoutUrl,
    this.paymongoPaymentId,
    this.stripePaymentIntentId,
    this.stripePaymentId,
    this.stripePaymentMethodId,
    this.stripePaymentFailureReason,
    this.paidAt,
    this.branchId,
    this.branchName,
    this.branchLat,
    this.branchLng,
    this.deliveryLat,
    this.deliveryLng,
    this.deliveryPoolOpen = false,
    this.riderLat,
    this.riderLng,
    this.driverId,
    this.driverName,
    this.driverPhone,
    this.driverStatus,
    this.stampEarned = false,
    this.tableReleased = false,
    this.pickupTime,
    this.serveware,
    this.estimatedDistanceKm,
    this.estimatedPrepMinutes,
    this.estimatedTravelMinutes,
    this.estimatedTotalMinutes,
    this.estimatedDeliveryAt,
    this.cancelledAt,
    this.cancelledBy,
    this.cancelledByRole,
    this.cancelReason,
    this.refundStatus = RefundStatus.none,
    this.refundAmount,
    this.refundedAt,
    this.refundId,
    this.refundFailureReason,
    this.receiptSentTo,
    this.receiptSentAt,
    this.receiptEmailStatus,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String userId;
  final String userName;
  final String? userEmail;
  final String? customerPhone;
  final String? customerBackupPhone;
  final List<OrderItem> items;
  final double total;
  final OrderType type;
  final String? tableNo;
  final String? address;
  final PaymentMethod payment;
  final PaymentStatus paymentStatus;
  final OrderStatus status;
  final String? note;
  final double? subtotal;
  final double deliveryFee;
  final double discount;
  final String? rewardCode;
  final String? paymongoCheckoutId;
  final String? paymongoCheckoutUrl;
  final String? paymongoPaymentId;
  final String? stripePaymentIntentId;
  final String? stripePaymentId;
  final String? stripePaymentMethodId;
  final String? stripePaymentFailureReason;
  final DateTime? paidAt;
  final String? branchId;
  final String? branchName;
  final double? branchLat;
  final double? branchLng;
  final double? deliveryLat;
  final double? deliveryLng;
  final bool deliveryPoolOpen;
  final double? riderLat;
  final double? riderLng;
  final String? driverId;
  final String? driverName;
  final String? driverPhone;
  final String? driverStatus;
  final bool stampEarned;
  final bool tableReleased;
  final String? pickupTime;
  final String? serveware;
  final double? estimatedDistanceKm;
  final int? estimatedPrepMinutes;
  final int? estimatedTravelMinutes;
  final int? estimatedTotalMinutes;
  final DateTime? estimatedDeliveryAt;
  final DateTime? cancelledAt;
  final String? cancelledBy;
  final String? cancelledByRole;
  final String? cancelReason;
  final RefundStatus refundStatus;
  final double? refundAmount;
  final DateTime? refundedAt;
  final String? refundId;
  final String? refundFailureReason;
  final String? receiptSentTo;
  final DateTime? receiptSentAt;
  final String? receiptEmailStatus;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  bool get isEligibleForRefund =>
      payment.isOnlinePayment &&
      paymentStatus == PaymentStatus.paid &&
      (refundStatus == RefundStatus.none || refundStatus == RefundStatus.failed);

  bool get isRefundCompleted =>
      refundStatus == RefundStatus.refunded ||
      paymentStatus == PaymentStatus.refunded;

  bool get canCustomerCancel => status == OrderStatus.received;

  bool get canStaffCancel =>
      status == OrderStatus.received ||
      status == OrderStatus.preparing ||
      status == OrderStatus.ready;

  bool get isReceiptEmailed =>
      receiptEmailStatus == 'sent' &&
      (receiptSentTo ?? '').trim().isNotEmpty;

  double get computedSubtotal =>
      subtotal ?? items.fold(0.0, (acc, item) => acc + item.total);

  int get totalItemQuantity => items.fold(0, (acc, item) => acc + item.qty);

  String get productTitle {
    if (items.isEmpty) return 'CafeGO Order';
    return items.map((i) => i.name).join(', ');
  }

  /// Primary item display title used on customer order cards without inline "+N more".
  String get primaryItemTitle =>
      items.isEmpty ? 'CafeGO Order' : items.first.name;

  /// Number of additional distinct line items beyond the first line item.
  int get extraItemCount => items.length > 1 ? items.length - 1 : 0;

  String get shortCode {
    if (id.startsWith('ORD-')) return '#$id';
    final tail = id.length >= 4 ? id.substring(id.length - 4) : id;
    return '#BB${tail.toUpperCase()}';
  }

  bool get requiresPrepayment =>
      !(type == OrderType.delivery && payment == PaymentMethod.cash);

  OrderStatus? get nextWorkflowStatus => switch (status) {
        OrderStatus.received => OrderStatus.preparing,
        OrderStatus.preparing => OrderStatus.ready,
        OrderStatus.ready => type == OrderType.delivery
            ? OrderStatus.outForDelivery
            : OrderStatus.completed,
        OrderStatus.outForDelivery => OrderStatus.completed,
        OrderStatus.completed => null,
        OrderStatus.cancelled => null,
      };

  String get customerStatusLabel {
    switch (status) {
      case OrderStatus.received:
        return paymentStatus == PaymentStatus.paid
            ? 'Pending Prep'
            : 'Pending Payment';
      case OrderStatus.preparing:
        return 'Preparing';
      case OrderStatus.ready:
        switch (type) {
          case OrderType.delivery:
            return 'Ready for Rider';
          case OrderType.dineIn:
            return 'Ready to Serve';
          case OrderType.pickup:
            return 'Ready for Pickup';
        }
      case OrderStatus.outForDelivery:
        return 'Out for Delivery';
      case OrderStatus.completed:
        return 'Completed';
      case OrderStatus.cancelled:
        return 'Cancelled';
    }
  }

  factory Order.fromFirestore(DocumentSnapshot doc) {
    final data = (doc.data() as Map<String, dynamic>?) ?? {};
    return Order.fromMap(data, id: doc.id);
  }

  factory Order.fromMap(Map<String, dynamic> map, {required String id}) {
    DateTime? parseDate(dynamic val) {
      if (val is Timestamp) return val.toDate();
      if (val is String) return DateTime.tryParse(val);
      if (val is int) return DateTime.fromMillisecondsSinceEpoch(val);
      return null;
    }

    final rawItems = map['items'] as List<dynamic>? ?? [];
    final items = rawItems
        .map((i) => OrderItem.fromMap(Map<String, dynamic>.from(i as Map)))
        .toList();

    return Order(
      id: id,
      userId: map['userId'] as String? ?? '',
      userName: map['userName'] as String? ?? '',
      userEmail: map['userEmail'] as String?,
      customerPhone: map['customerPhone'] as String?,
      customerBackupPhone: map['customerBackupPhone'] as String?,
      items: items,
      subtotal: (map['subtotal'] as num?)?.toDouble(),
      deliveryFee: (map['deliveryFee'] as num?)?.toDouble() ?? 0.0,
      discount: (map['discount'] as num?)?.toDouble() ?? 0.0,
      rewardCode: map['rewardCode'] as String?,
      total: (map['total'] as num?)?.toDouble() ?? 0.0,
      type: OrderType.fromString(map['type'] as String? ?? 'pickup'),
      tableNo: map['tableNo'] as String?,
      address: map['address'] as String?,
      payment: PaymentMethod.fromString(map['payment'] as String? ?? 'counter'),
      paymentStatus:
          PaymentStatus.fromString(map['paymentStatus'] as String? ?? 'unpaid'),
      status: OrderStatus.fromString(map['status'] as String? ?? 'received'),
      note: map['note'] as String?,
      paymongoCheckoutId: map['paymongoCheckoutId'] as String?,
      paymongoCheckoutUrl: map['paymongoCheckoutUrl'] as String?,
      paymongoPaymentId: map['paymongoPaymentId'] as String?,
      stripePaymentIntentId: map['stripePaymentIntentId'] as String?,
      stripePaymentId: map['stripePaymentId'] as String?,
      stripePaymentMethodId: map['stripePaymentMethodId'] as String?,
      stripePaymentFailureReason:
          map['stripePaymentFailureReason'] as String?,
      paidAt: parseDate(map['paidAt']),
      branchId: map['branchId'] as String?,
      branchName: map['branchName'] as String?,
      branchLat: (map['branchLat'] as num?)?.toDouble(),
      branchLng: (map['branchLng'] as num?)?.toDouble(),
      deliveryLat: (map['deliveryLat'] as num?)?.toDouble(),
      deliveryLng: (map['deliveryLng'] as num?)?.toDouble(),
      deliveryPoolOpen: map['deliveryPoolOpen'] as bool? ?? false,
      riderLat: (map['riderLat'] as num?)?.toDouble(),
      riderLng: (map['riderLng'] as num?)?.toDouble(),
      driverId: map['driverId'] as String?,
      driverName: map['driverName'] as String?,
      driverPhone: map['driverPhone'] as String?,
      driverStatus: map['driverStatus'] as String?,
      stampEarned: map['stampEarned'] as bool? ?? false,
      tableReleased: map['tableReleased'] as bool? ?? false,
      pickupTime: map['pickupTime'] as String?,
      serveware: map['serveware'] as String?,
      estimatedDistanceKm: (map['estimatedDistanceKm'] as num?)?.toDouble(),
      estimatedPrepMinutes: (map['estimatedPrepMinutes'] as num?)?.toInt(),
      estimatedTravelMinutes: (map['estimatedTravelMinutes'] as num?)?.toInt(),
      estimatedTotalMinutes: (map['estimatedTotalMinutes'] as num?)?.toInt(),
      estimatedDeliveryAt: parseDate(map['estimatedDeliveryAt']),
      cancelledAt: parseDate(map['cancelledAt']),
      cancelledBy: map['cancelledBy'] as String?,
      cancelledByRole: map['cancelledByRole'] as String?,
      cancelReason: map['cancelReason'] as String?,
      refundStatus: RefundStatus.fromString(map['refundStatus'] as String?),
      refundAmount: (map['refundAmount'] as num?)?.toDouble(),
      refundedAt: parseDate(map['refundedAt']),
      refundId: map['refundId'] as String?,
      refundFailureReason: map['refundFailureReason'] as String?,
      receiptSentTo: map['receiptSentTo'] as String?,
      receiptSentAt: parseDate(map['receiptSentAt']),
      receiptEmailStatus: map['receiptEmailStatus'] as String?,
      createdAt: parseDate(map['createdAt']),
      updatedAt: parseDate(map['updatedAt']),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'userId': userId,
      'userName': userName,
      if (userEmail != null && userEmail!.isNotEmpty) 'userEmail': userEmail,
      if (customerPhone != null && customerPhone!.isNotEmpty)
        'customerPhone': customerPhone,
      if (customerBackupPhone != null && customerBackupPhone!.isNotEmpty)
        'customerBackupPhone': customerBackupPhone,
      'items': items.map((i) => i.toMap()).toList(),
      'subtotal': computedSubtotal,
      'deliveryFee': deliveryFee,
      'discount': discount,
      if (rewardCode != null && rewardCode!.isNotEmpty)
        'rewardCode': rewardCode,
      'total': total,
      'type': type.value,
      if (tableNo != null) 'tableNo': tableNo,
      if (address != null) 'address': address,
      'payment': payment.value,
      'paymentStatus': paymentStatus.value,
      'status': status.value,
      if (note != null) 'note': note,
      if (paymongoCheckoutId != null)
        'paymongoCheckoutId': paymongoCheckoutId,
      if (paymongoCheckoutUrl != null)
        'paymongoCheckoutUrl': paymongoCheckoutUrl,
      if (paymongoPaymentId != null) 'paymongoPaymentId': paymongoPaymentId,
      if (stripePaymentIntentId != null)
        'stripePaymentIntentId': stripePaymentIntentId,
      if (stripePaymentId != null) 'stripePaymentId': stripePaymentId,
      if (stripePaymentMethodId != null)
        'stripePaymentMethodId': stripePaymentMethodId,
      if (stripePaymentFailureReason != null)
        'stripePaymentFailureReason': stripePaymentFailureReason,
      if (paidAt != null) 'paidAt': Timestamp.fromDate(paidAt!),
      if (branchId != null) 'branchId': branchId,
      if (branchName != null) 'branchName': branchName,
      if (branchLat != null) 'branchLat': branchLat,
      if (branchLng != null) 'branchLng': branchLng,
      if (deliveryLat != null) 'deliveryLat': deliveryLat,
      if (deliveryLng != null) 'deliveryLng': deliveryLng,
      'deliveryPoolOpen': deliveryPoolOpen,
      if (riderLat != null) 'riderLat': riderLat,
      if (riderLng != null) 'riderLng': riderLng,
      if (driverId != null) 'driverId': driverId,
      if (driverName != null) 'driverName': driverName,
      if (driverPhone != null) 'driverPhone': driverPhone,
      if (driverStatus != null) 'driverStatus': driverStatus,
      'stampEarned': stampEarned,
      'tableReleased': tableReleased,
      if (pickupTime != null) 'pickupTime': pickupTime,
      if (serveware != null) 'serveware': serveware,
      if (estimatedDistanceKm != null)
        'estimatedDistanceKm': estimatedDistanceKm,
      if (estimatedPrepMinutes != null)
        'estimatedPrepMinutes': estimatedPrepMinutes,
      if (estimatedTravelMinutes != null)
        'estimatedTravelMinutes': estimatedTravelMinutes,
      if (estimatedTotalMinutes != null)
        'estimatedTotalMinutes': estimatedTotalMinutes,
      if (estimatedDeliveryAt != null)
        'estimatedDeliveryAt': Timestamp.fromDate(estimatedDeliveryAt!),
      if (cancelledAt != null) 'cancelledAt': Timestamp.fromDate(cancelledAt!),
      if (cancelledBy != null) 'cancelledBy': cancelledBy,
      if (cancelledByRole != null) 'cancelledByRole': cancelledByRole,
      if (cancelReason != null) 'cancelReason': cancelReason,
      if (refundStatus != RefundStatus.none) 'refundStatus': refundStatus.value,
      if (refundAmount != null) 'refundAmount': refundAmount,
      if (refundedAt != null) 'refundedAt': Timestamp.fromDate(refundedAt!),
      if (refundId != null) 'refundId': refundId,
      if (refundFailureReason != null)
        'refundFailureReason': refundFailureReason,
      if (receiptSentTo != null) 'receiptSentTo': receiptSentTo,
      if (receiptSentAt != null)
        'receiptSentAt': Timestamp.fromDate(receiptSentAt!),
      if (receiptEmailStatus != null)
        'receiptEmailStatus': receiptEmailStatus,
      if (createdAt != null) 'createdAt': Timestamp.fromDate(createdAt!),
      if (updatedAt != null) 'updatedAt': Timestamp.fromDate(updatedAt!),
    };
  }

  Order copyWith({
    String? id,
    String? userId,
    String? userName,
    String? userEmail,
    String? customerPhone,
    String? customerBackupPhone,
    List<OrderItem>? items,
    double? subtotal,
    double? deliveryFee,
    double? discount,
    String? rewardCode,
    double? total,
    OrderType? type,
    String? tableNo,
    String? address,
    PaymentMethod? payment,
    PaymentStatus? paymentStatus,
    OrderStatus? status,
    String? note,
    String? paymongoCheckoutId,
    String? paymongoCheckoutUrl,
    String? paymongoPaymentId,
    String? stripePaymentIntentId,
    String? stripePaymentId,
    String? stripePaymentMethodId,
    String? stripePaymentFailureReason,
    DateTime? paidAt,
    String? branchId,
    String? branchName,
    double? branchLat,
    double? branchLng,
    double? deliveryLat,
    double? deliveryLng,
    bool? deliveryPoolOpen,
    double? riderLat,
    double? riderLng,
    String? driverId,
    String? driverName,
    String? driverPhone,
    String? driverStatus,
    bool? stampEarned,
    bool? tableReleased,
    String? pickupTime,
    String? serveware,
    double? estimatedDistanceKm,
    int? estimatedPrepMinutes,
    int? estimatedTravelMinutes,
    int? estimatedTotalMinutes,
    DateTime? estimatedDeliveryAt,
    DateTime? cancelledAt,
    String? cancelledBy,
    String? cancelledByRole,
    String? cancelReason,
    RefundStatus? refundStatus,
    double? refundAmount,
    DateTime? refundedAt,
    String? refundId,
    String? refundFailureReason,
    String? receiptSentTo,
    DateTime? receiptSentAt,
    String? receiptEmailStatus,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Order(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      userName: userName ?? this.userName,
      userEmail: userEmail ?? this.userEmail,
      customerPhone: customerPhone ?? this.customerPhone,
      customerBackupPhone: customerBackupPhone ?? this.customerBackupPhone,
      items: items ?? this.items,
      subtotal: subtotal ?? this.subtotal,
      deliveryFee: deliveryFee ?? this.deliveryFee,
      discount: discount ?? this.discount,
      rewardCode: rewardCode ?? this.rewardCode,
      total: total ?? this.total,
      type: type ?? this.type,
      tableNo: tableNo ?? this.tableNo,
      address: address ?? this.address,
      payment: payment ?? this.payment,
      paymentStatus: paymentStatus ?? this.paymentStatus,
      status: status ?? this.status,
      note: note ?? this.note,
      paymongoCheckoutId: paymongoCheckoutId ?? this.paymongoCheckoutId,
      paymongoCheckoutUrl: paymongoCheckoutUrl ?? this.paymongoCheckoutUrl,
      paymongoPaymentId: paymongoPaymentId ?? this.paymongoPaymentId,
      stripePaymentIntentId:
          stripePaymentIntentId ?? this.stripePaymentIntentId,
      stripePaymentId: stripePaymentId ?? this.stripePaymentId,
      stripePaymentMethodId:
          stripePaymentMethodId ?? this.stripePaymentMethodId,
      stripePaymentFailureReason:
          stripePaymentFailureReason ?? this.stripePaymentFailureReason,
      paidAt: paidAt ?? this.paidAt,
      branchId: branchId ?? this.branchId,
      branchName: branchName ?? this.branchName,
      branchLat: branchLat ?? this.branchLat,
      branchLng: branchLng ?? this.branchLng,
      deliveryLat: deliveryLat ?? this.deliveryLat,
      deliveryLng: deliveryLng ?? this.deliveryLng,
      deliveryPoolOpen: deliveryPoolOpen ?? this.deliveryPoolOpen,
      riderLat: riderLat ?? this.riderLat,
      riderLng: riderLng ?? this.riderLng,
      driverId: driverId ?? this.driverId,
      driverName: driverName ?? this.driverName,
      driverPhone: driverPhone ?? this.driverPhone,
      driverStatus: driverStatus ?? this.driverStatus,
      stampEarned: stampEarned ?? this.stampEarned,
      tableReleased: tableReleased ?? this.tableReleased,
      pickupTime: pickupTime ?? this.pickupTime,
      serveware: serveware ?? this.serveware,
      estimatedDistanceKm: estimatedDistanceKm ?? this.estimatedDistanceKm,
      estimatedPrepMinutes: estimatedPrepMinutes ?? this.estimatedPrepMinutes,
      estimatedTravelMinutes:
          estimatedTravelMinutes ?? this.estimatedTravelMinutes,
      estimatedTotalMinutes:
          estimatedTotalMinutes ?? this.estimatedTotalMinutes,
      estimatedDeliveryAt: estimatedDeliveryAt ?? this.estimatedDeliveryAt,
      cancelledAt: cancelledAt ?? this.cancelledAt,
      cancelledBy: cancelledBy ?? this.cancelledBy,
      cancelledByRole: cancelledByRole ?? this.cancelledByRole,
      cancelReason: cancelReason ?? this.cancelReason,
      refundStatus: refundStatus ?? this.refundStatus,
      refundAmount: refundAmount ?? this.refundAmount,
      refundedAt: refundedAt ?? this.refundedAt,
      refundId: refundId ?? this.refundId,
      refundFailureReason: refundFailureReason ?? this.refundFailureReason,
      receiptSentTo: receiptSentTo ?? this.receiptSentTo,
      receiptSentAt: receiptSentAt ?? this.receiptSentAt,
      receiptEmailStatus: receiptEmailStatus ?? this.receiptEmailStatus,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Order &&
          runtimeType == other.runtimeType &&
          id == other.id &&
          userId == other.userId &&
          total == other.total &&
          status == other.status &&
          paymentStatus == other.paymentStatus &&
          driverId == other.driverId &&
          stampEarned == other.stampEarned &&
          tableReleased == other.tableReleased &&
          riderLat == other.riderLat &&
          riderLng == other.riderLng;

  @override
  int get hashCode => Object.hash(
        id,
        userId,
        total,
        status,
        paymentStatus,
        stampEarned,
        tableReleased,
        riderLat,
        riderLng,
      );
}
