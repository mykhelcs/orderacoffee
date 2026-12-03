import 'package:cloud_firestore/cloud_firestore.dart';

/// Supported event types for role-scoped, idempotent Firestore notifications.
class NotificationEventType {
  NotificationEventType._();

  static const String orderReceived = 'order_received';
  static const String paymentPaid = 'payment_paid';
  static const String paymentFailed = 'payment_failed';
  static const String orderPreparing = 'order_preparing';
  static const String orderReady = 'order_ready';
  static const String driverAssigned = 'driver_assigned';
  static const String driverReassigned = 'driver_reassigned';
  static const String outForDelivery = 'out_for_delivery';
  static const String orderCompleted = 'order_completed';
  static const String orderCancelled = 'order_cancelled';
  static const String refundPending = 'refund_pending';
  static const String refundRefunded = 'refund_refunded';
  static const String refundFailed = 'refund_failed';
}

/// Persistent notification stored in Firestore `/notifications/{id}`.
///
/// Strictly scoped by [recipientTarget] (`<uid>`, `'role:staff'`, or `'role:admin'`)
/// and never stores sensitive payment card numbers, CVCs, or expiries.
class AppNotification {
  const AppNotification({
    required this.id,
    this.recipientId,
    required this.recipientRole,
    required this.recipientTarget,
    required this.orderId,
    required this.type,
    required this.title,
    required this.message,
    this.createdAt,
    this.isRead = false,
    this.readAt,
    this.actorId,
    this.actorRole,
    this.orderType,
    this.deliveryAddress,
    this.customerPhone,
    this.deliveryLat,
    this.deliveryLng,
  });

  final String id;
  final String? recipientId;
  final String recipientRole;
  final String recipientTarget;
  final String orderId;
  final String type;
  final String title;
  final String message;
  final DateTime? createdAt;
  final bool isRead;
  final DateTime? readAt;
  final String? actorId;
  final String? actorRole;
  final String? orderType;
  final String? deliveryAddress;
  final String? customerPhone;
  final double? deliveryLat;
  final double? deliveryLng;

  static String targetFor({String? recipientId, required String recipientRole}) {
    final cleanUid = recipientId?.trim() ?? '';
    if (cleanUid.isNotEmpty) return cleanUid;
    return 'role:$recipientRole';
  }

  factory AppNotification.fromFirestore(DocumentSnapshot doc) {
    final data = (doc.data() as Map<String, dynamic>?) ?? {};
    return AppNotification.fromMap(data, id: doc.id);
  }

  factory AppNotification.fromMap(
    Map<String, dynamic> map, {
    required String id,
  }) {
    DateTime? parseDate(dynamic val) {
      if (val is Timestamp) return val.toDate();
      if (val is String) return DateTime.tryParse(val);
      if (val is int) return DateTime.fromMillisecondsSinceEpoch(val);
      return null;
    }

    final role = (map['recipientRole'] as String?) ?? 'customer';
    final recId = map['recipientId'] as String?;

    return AppNotification(
      id: id,
      recipientId: recId,
      recipientRole: role,
      recipientTarget:
          (map['recipientTarget'] as String?) ?? targetFor(recipientId: recId, recipientRole: role),
      orderId: map['orderId'] as String? ?? '',
      type: map['type'] as String? ?? NotificationEventType.orderReceived,
      title: map['title'] as String? ?? '',
      message: map['message'] as String? ?? '',
      createdAt: parseDate(map['createdAt']),
      isRead: map['isRead'] as bool? ?? false,
      readAt: parseDate(map['readAt']),
      actorId: map['actorId'] as String?,
      actorRole: map['actorRole'] as String?,
      orderType: map['orderType'] as String?,
      deliveryAddress: map['deliveryAddress'] as String?,
      customerPhone: map['customerPhone'] as String?,
      deliveryLat: (map['deliveryLat'] as num?)?.toDouble(),
      deliveryLng: (map['deliveryLng'] as num?)?.toDouble(),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      if (recipientId != null && recipientId!.trim().isNotEmpty)
        'recipientId': recipientId!.trim()
      else
        'recipientId': null,
      'recipientRole': recipientRole,
      'recipientTarget': recipientTarget,
      'orderId': orderId,
      'type': type,
      'title': title,
      'message': message,
      'createdAt': createdAt != null
          ? Timestamp.fromDate(createdAt!)
          : FieldValue.serverTimestamp(),
      'isRead': isRead,
      if (readAt != null) 'readAt': Timestamp.fromDate(readAt!),
      if (actorId != null) 'actorId': actorId,
      if (actorRole != null) 'actorRole': actorRole,
      if (orderType != null) 'orderType': orderType,
      if (deliveryAddress != null) 'deliveryAddress': deliveryAddress,
      if (customerPhone != null) 'customerPhone': customerPhone,
      if (deliveryLat != null) 'deliveryLat': deliveryLat,
      if (deliveryLng != null) 'deliveryLng': deliveryLng,
    };
  }

  AppNotification copyWith({
    String? id,
    String? recipientId,
    String? recipientRole,
    String? recipientTarget,
    String? orderId,
    String? type,
    String? title,
    String? message,
    DateTime? createdAt,
    bool? isRead,
    DateTime? readAt,
    String? actorId,
    String? actorRole,
    String? orderType,
    String? deliveryAddress,
    String? customerPhone,
    double? deliveryLat,
    double? deliveryLng,
  }) {
    return AppNotification(
      id: id ?? this.id,
      recipientId: recipientId ?? this.recipientId,
      recipientRole: recipientRole ?? this.recipientRole,
      recipientTarget: recipientTarget ?? this.recipientTarget,
      orderId: orderId ?? this.orderId,
      type: type ?? this.type,
      title: title ?? this.title,
      message: message ?? this.message,
      createdAt: createdAt ?? this.createdAt,
      isRead: isRead ?? this.isRead,
      readAt: readAt ?? this.readAt,
      actorId: actorId ?? this.actorId,
      actorRole: actorRole ?? this.actorRole,
      orderType: orderType ?? this.orderType,
      deliveryAddress: deliveryAddress ?? this.deliveryAddress,
      customerPhone: customerPhone ?? this.customerPhone,
      deliveryLat: deliveryLat ?? this.deliveryLat,
      deliveryLng: deliveryLng ?? this.deliveryLng,
    );
  }
}
