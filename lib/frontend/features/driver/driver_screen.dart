import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:latlong2/latlong.dart';

import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/services/delivery_eta_calculator.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
import 'package:orderacoffee/core/url_opener.dart';
import 'package:orderacoffee/core/utils.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';
import 'package:orderacoffee/frontend/widgets/app_logo.dart';
import 'package:orderacoffee/frontend/widgets/brand_button.dart';
import 'package:orderacoffee/frontend/widgets/ghost_button.dart';
import 'package:orderacoffee/frontend/widgets/live_order_map.dart';
import 'package:orderacoffee/frontend/widgets/notification_bell_button.dart';
import 'package:orderacoffee/frontend/widgets/status_badge.dart';
import 'driver_provider.dart';

class DriverScreen extends ConsumerStatefulWidget {
  const DriverScreen({super.key});

  @override
  ConsumerState<DriverScreen> createState() => _DriverScreenState();
}

class _DriverScreenState extends ConsumerState<DriverScreen> {
  bool? _onlineOverride;
  bool _isSubmitting = false;
  bool _isLiveGpsSharing = false;
  String? _activeOrderId;

  Future<void> _refreshDriverFeed() async {
    ref.invalidate(deliveryOrdersStreamProvider);
    try {
      await ref.read(authProvider.notifier).refreshProfile();
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }

  Future<void> _toggleLiveGps(Order order) async {
    final notifier = ref.read(driverProvider);
    if (_isLiveGpsSharing) {
      await notifier.stopLiveGpsTracking();
      if (mounted) {
        setState(() => _isLiveGpsSharing = false);
      }
      return;
    }
    final started = await notifier.startLiveGpsTracking(
      order.id,
      onError: (err) {
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..removeCurrentSnackBar()
            ..showSnackBar(
              SnackBar(content: Text('Live GPS sync error: $err')),
            );
        }
      },
    );
    if (!mounted) return;
    if (!started) {
      ScaffoldMessenger.of(context)
        ..removeCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'Enable device location permission to stream live driver GPS.',
            ),
          ),
        );
      return;
    }
    setState(() => _isLiveGpsSharing = true);
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('Live device GPS sharing started!'),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final bgCol = isDark ? AppColors.bgDark : AppColors.bgLight;
    final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;
    final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;
    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
    final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;
    final brandCol = isDark ? AppColors.brandDark : AppColors.brandLight;

    final authState = ref.watch(authProvider);
    final driverProfile = authState.profile;
    final driverUid = driverProfile?.uid ?? 'driver_demo';
    final isOnline = _onlineOverride ?? (driverProfile?.isAvailable ?? true);
    final driverName = driverProfile?.name ?? 'Delivery Partner';
    final rawVehicleType = driverProfile?.vehicleType?.trim();
    final vehicleTypeLabel = (rawVehicleType != null && rawVehicleType.isNotEmpty)
        ? '${rawVehicleType[0].toUpperCase()}${rawVehicleType.substring(1)}'
        : 'Motorcycle';
    final vehiclePlateLabel =
        (driverProfile?.vehicleNumber?.trim().isNotEmpty ?? false)
            ? driverProfile!.vehicleNumber!.trim()
            : 'No plate';
    final ratingLabel = driverProfile?.averageRating != null
        ? driverProfile!.averageRating!.toStringAsFixed(1)
        : 'New';

    final allOrders = ref.watch(deliveryOrdersStreamProvider).valueOrNull ?? [];

    // Single-driver dashboard:
    // - Active deliveries: any non-completed delivery already picked up / out for delivery.
    // - Ready deliveries: any order marked Ready automatically appears without manual assignment.
    final activeDeliveries = allOrders.where((o) =>
        o.type == OrderType.delivery &&
        (o.status == OrderStatus.outForDelivery ||
            (o.driverId == driverUid &&
                o.status == OrderStatus.preparing))).toList();
    if (_activeOrderId != null) {
      final idx = activeDeliveries.indexWhere((o) => o.id == _activeOrderId);
      if (idx > 0) {
        final prioritized = activeDeliveries.removeAt(idx);
        activeDeliveries.insert(0, prioritized);
      }
    }

    final readyOrders = allOrders.where((o) =>
        o.type == OrderType.delivery &&
        o.status == OrderStatus.ready).toList();

    // Completed deliveries count for the single-driver dashboard
    final completedDeliveries = allOrders.where((o) =>
        o.type == OrderType.delivery &&
        o.status == OrderStatus.completed).toList();
    final todayEarnings = completedDeliveries.length * 45.0; // ₱45 delivery commission

    return Scaffold(
      backgroundColor: bgCol,
      body: SafeArea(
        child: Column(
          children: [
            // ── Top Bar ──
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: cardBg,
                border: Border(bottom: BorderSide(color: lineCol)),
              ),
              child: Row(
                children: [
                  const AppLogo(fontSize: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: brandCol.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: brandCol.withValues(alpha: 0.5),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.two_wheeler_rounded,
                                size: 12,
                                color: Color(0xFFD4A373),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'DRIVER WORKSPACE',
                                maxLines: 1,
                                softWrap: false,
                                style: GoogleFonts.figtree(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.5,
                                  color: brandCol,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  NotificationBellButton(iconColor: muteCol),
                  IconButton(
                    tooltip: 'Sign Out',
                    padding: const EdgeInsets.all(6),
                    constraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 34,
                    ),
                    icon: Icon(Icons.logout_rounded, size: 20, color: muteCol),
                    onPressed: () async {
                      await ref.read(authProvider.notifier).signOut();
                      if (context.mounted) {
                        context.go('/login');
                      }
                    },
                  ),
                ],
              ),
            ),

            // ── Driver Status Banner ──
            Padding(
              padding: const EdgeInsets.all(16),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: lineCol),
                ),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 24,
                      backgroundColor: brandCol.withValues(alpha: 0.15),
                      child: Icon(Icons.person_pin_circle_rounded, color: brandCol, size: 26),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            driverName,
                            style: GoogleFonts.playfairDisplay(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: inkCol,
                            ),
                          ),
                          Text(
                            '$vehicleTypeLabel • $vehiclePlateLabel • ⭐ $ratingLabel',
                            style: GoogleFonts.figtree(fontSize: 12, color: muteCol),
                          ),
                        ],
                      ),
                    ),
                    // Online Toggle Switch
                    Column(
                      children: [
                        Switch.adaptive(
                          value: isOnline,
                          activeTrackColor: Colors.green,
                          onChanged: (val) async {
                            setState(() => _onlineOverride = val);
                            try {
                              await ref
                                  .read(driverProvider)
                                  .setAvailability(driverUid, val);
                            } catch (e) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('Could not update status: $e'),
                                  ),
                                );
                              }
                            }
                          },
                        ),
                        Text(
                          isOnline ? 'Online' : 'Offline',
                          style: GoogleFonts.figtree(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: isOnline ? Colors.green : Colors.grey,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),

            // ── Earnings Summary Cards ──
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
                      decoration: BoxDecoration(
                        color: cardBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: lineCol),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Today Earnings', style: GoogleFonts.figtree(fontSize: 11, color: muteCol)),
                          const SizedBox(height: 4),
                          Text(
                            peso(todayEarnings),
                            style: GoogleFonts.figtree(fontSize: 18, fontWeight: FontWeight.w800, color: brandCol),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
                      decoration: BoxDecoration(
                        color: cardBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: lineCol),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Completed', style: GoogleFonts.figtree(fontSize: 11, color: muteCol)),
                          const SizedBox(height: 4),
                          Text(
                            '${completedDeliveries.length} trips',
                            style: GoogleFonts.figtree(fontSize: 18, fontWeight: FontWeight.w800, color: inkCol),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 16),

            // ── Active Delivery & Ready Orders Dashboard ──
            Expanded(
              child: _buildDriverDashboardBody(
                context,
                isOnline: isOnline,
                activeDeliveries: activeDeliveries,
                readyOrders: readyOrders,
                cardBg: cardBg,
                lineCol: lineCol,
                inkCol: inkCol,
                muteCol: muteCol,
                brandCol: brandCol,
                driverUid: driverUid,
                driverName: driverName,
                driverPhone: driverProfile?.phone,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDriverDashboardBody(
    BuildContext context, {
    required bool isOnline,
    required List<Order> activeDeliveries,
    required List<Order> readyOrders,
    required Color cardBg,
    required Color lineCol,
    required Color inkCol,
    required Color muteCol,
    required Color brandCol,
    required String driverUid,
    required String driverName,
    required String? driverPhone,
  }) {
    if (!isOnline && activeDeliveries.isEmpty) {
      return LayoutBuilder(
        builder: (context, constraints) {
          return RefreshIndicator(
            onRefresh: _refreshDriverFeed,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.bedtime_outlined, size: 48, color: muteCol),
                        const SizedBox(height: 12),
                        Text(
                          'You are Currently Offline',
                          style: GoogleFonts.playfairDisplay(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: inkCol,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Turn switch online above to view orders ready for pickup & delivery.',
                          style: GoogleFonts.figtree(color: muteCol),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
    }

    if (activeDeliveries.isEmpty && readyOrders.isEmpty) {
      return LayoutBuilder(
        builder: (context, constraints) {
          return RefreshIndicator(
            onRefresh: _refreshDriverFeed,
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.moped_rounded, size: 48, color: brandCol),
                        const SizedBox(height: 12),
                        Text(
                          'Looking for Delivery Orders...',
                          style: GoogleFonts.playfairDisplay(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: inkCol,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Ready delivery orders will appear here automatically once prepared by the kitchen.',
                          style: GoogleFonts.figtree(color: muteCol),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      );
    }

    return RefreshIndicator(
      onRefresh: _refreshDriverFeed,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          for (final active in activeDeliveries) ...[
            _buildActiveDeliveryCard(
              context,
              active,
              cardBg,
              lineCol,
              inkCol,
              muteCol,
              brandCol,
            ),
            const SizedBox(height: 16),
          ],
          if (isOnline && readyOrders.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Text(
                'Ready for Pickup & Delivery (${readyOrders.length})',
                style: GoogleFonts.playfairDisplay(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: inkCol,
                ),
              ),
            ),
            const SizedBox(height: 6),
            for (final o in readyOrders)
              _buildReadyOrderCard(
                context,
                o,
                cardBg: cardBg,
                lineCol: lineCol,
                inkCol: inkCol,
                muteCol: muteCol,
                driverUid: driverUid,
                driverName: driverName,
                driverPhone: driverPhone,
              ),
          ],
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Widget _buildActiveDeliveryCard(
    BuildContext context,
    Order order,
    Color cardBg,
    Color lineCol,
    Color inkCol,
    Color muteCol,
    Color brandCol,
  ) {
    final isCOD = order.payment == PaymentMethod.cash &&
        order.paymentStatus != PaymentStatus.paid;
    final branchLoc = (order.branchLat != null && order.branchLng != null)
        ? LatLng(order.branchLat!, order.branchLng!)
        : LocationService.defaultBranch.coordinates;
    final destLoc = (order.deliveryLat != null && order.deliveryLng != null)
        ? LatLng(order.deliveryLat!, order.deliveryLng!)
        : LocationService.defaultCustomerCoordinates;
    final riderLoc = (order.riderLat != null && order.riderLng != null)
        ? LatLng(order.riderLat!, order.riderLng!)
        : branchLoc;
    final activeRoute =
        DeliveryEtaCalculator.estimateRouteFallback(riderLoc, destLoc);
    final remainingKm = activeRoute.distanceKm;
    final remainingTravelMins = activeRoute.travelMinutes;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.green.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.green.withValues(alpha: 0.4)),
          ),
          child: Row(
            children: [
              const Icon(Icons.navigation_rounded, color: Colors.green, size: 24),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'ACTIVE DELIVERY IN PROGRESS',
                      style: GoogleFonts.figtree(fontSize: 11, fontWeight: FontWeight.w800, color: Colors.green[800]),
                    ),
                    Text(
                      'Destination: ${order.address ?? 'Standard Delivery'}',
                      style: GoogleFonts.figtree(fontSize: 13, fontWeight: FontWeight.w600, color: inkCol),
                    ),
                    Text(
                      (order.deliveryLat != null && order.deliveryLng != null)
                          ? 'GPS Pin: ${order.deliveryLat!.toStringAsFixed(5)}, ${order.deliveryLng!.toStringAsFixed(5)}'
                          : 'GPS Pin: Not available on order',
                      style: GoogleFonts.figtree(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: (order.deliveryLat != null && order.deliveryLng != null)
                            ? muteCol
                            : AppColors.bad,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  final mapsUrl = DriverNotifier.googleMapsNavigationUrl(order);
                  if (mapsUrl == null) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context)
                        ..removeCurrentSnackBar()
                        ..showSnackBar(
                          const SnackBar(
                            content: Text(
                              'No GPS coordinates attached to this delivery order. Contact staff to confirm address.',
                            ),
                          ),
                        );
                    }
                    return;
                  }
                  final opened = await openExternalUrl(mapsUrl, newTab: true);
                  if (!opened && context.mounted) {
                    ScaffoldMessenger.of(context)
                      ..removeCurrentSnackBar()
                      ..showSnackBar(
                        SnackBar(
                          content: Text(
                            'Open Maps: ${order.deliveryLat!.toStringAsFixed(5)}, ${order.deliveryLng!.toStringAsFixed(5)}',
                          ),
                        ),
                      );
                  }
                },
                icon: const Icon(Icons.directions_rounded, size: 16),
                label: Text(
                  'Navigate',
                  style: GoogleFonts.figtree(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),

        // Live GPS Tracker Map on Rider Side
        LiveOrderMap(
          branchLocation: branchLoc,
          branchName: order.branchName ?? 'CafeGO Branch',
          customerLocation: destLoc,
          riderLocation: riderLoc,
          distanceOverrideKm: remainingKm,
          etaOverrideMinutes: remainingTravelMins,
          includePrepInEta: false,
          showRider: true,
          height: 190,
        ),
        const SizedBox(height: 8),
        Text(
          'Live Rider Tracker • ${remainingKm.toStringAsFixed(1)} km (${remainingTravelMins <= 1 ? 'Arriving' : '~$remainingTravelMins mins'}) to customer • ${riderLoc.latitude.toStringAsFixed(4)}, ${riderLoc.longitude.toStringAsFixed(4)}',
          style: GoogleFonts.figtree(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: muteCol,
          ),
        ),
        const SizedBox(height: 14),

        // Customer Details Card
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: lineCol),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      order.userName.isNotEmpty ? order.userName : 'Customer',
                      style: GoogleFonts.playfairDisplay(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: inkCol,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  StatusBadge(
                    status: order.status,
                    customLabel: order.customerStatusLabel,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Payment: ${order.payment.label} (${isCOD ? 'COLLECT CASH' : 'PREPAID ONLINE'})',
                style: GoogleFonts.figtree(fontSize: 13, fontWeight: FontWeight.w600, color: isCOD ? Colors.amber[800] : Colors.green),
              ),
              const SizedBox(height: 8),
              Text('Items: ${order.items.map((i) => '${i.qty}x ${i.name}').join(', ')}', style: GoogleFonts.figtree(color: muteCol, fontSize: 13)),
              Builder(
                builder: (context) {
                  final primary = DriverNotifier.extractCustomerPhone(order);
                  final backup = DriverNotifier.extractBackupPhone(order);
                  final phoneLine = primary != null
                      ? 'Customer Phone: $primary${backup != null && backup != primary ? ' (Backup: $backup)' : ''}'
                      : (backup != null
                          ? 'Backup Phone: $backup'
                          : 'Customer Phone: Not provided');
                  return Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      phoneLine,
                      style: GoogleFonts.figtree(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: (primary != null || backup != null)
                            ? inkCol
                            : AppColors.bad,
                      ),
                    ),
                  );
                },
              ),
              if ((order.note ?? '').isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('Note: ${order.note}', style: GoogleFonts.figtree(fontSize: 12, color: AppColors.crema)),
              ],
              const Divider(height: 20),
              Row(
                children: [
                  Expanded(
                    child: GhostButton(
                      label: 'Call Customer',
                      icon: Icons.phone_in_talk_rounded,
                      onPressed: () async {
                        final primary =
                            DriverNotifier.extractCustomerPhone(order);
                        final backup = DriverNotifier.extractBackupPhone(order);
                        final targetPhone = primary ?? backup;
                        if (targetPhone == null || targetPhone.isEmpty) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context)
                              ..removeCurrentSnackBar()
                              ..showSnackBar(
                                SnackBar(
                                  content: Text(
                                    'No customer phone available for ${order.userName.isNotEmpty ? order.userName : 'this customer'}.',
                                  ),
                                ),
                              );
                          }
                          return;
                        }
                        final launched = await openExternalUrl(
                          'tel:$targetPhone',
                          newTab: false,
                        );
                        if (!launched && context.mounted) {
                          ScaffoldMessenger.of(context)
                            ..removeCurrentSnackBar()
                            ..showSnackBar(
                              SnackBar(
                                content: Text(
                                  'Customer phone: $targetPhone${backup != null && backup != targetPhone ? ' (Backup: $backup)' : ''}',
                                ),
                              ),
                            );
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: GhostButton(
                      label: 'Advance Rider GPS',
                      icon: Icons.gps_fixed_rounded,
                      onPressed: () async {
                        try {
                          await ref.read(driverProvider).advanceRiderGps(order);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Rider GPS tracker updated on customer map!',
                                ),
                              ),
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Failed to update GPS: $e')),
                            );
                          }
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              if (order.status == OrderStatus.outForDelivery) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Share Live Device GPS',
                              style: GoogleFonts.figtree(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: inkCol,
                              ),
                            ),
                            Text(
                              _isLiveGpsSharing
                                  ? 'Streaming live location to customer tracking map'
                                  : 'Enable automatic GPS updates while driving',
                              style: GoogleFonts.figtree(
                                fontSize: 11.5,
                                color: muteCol,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch.adaptive(
                        key: const Key('driver_live_gps_switch'),
                        value: _isLiveGpsSharing,
                        activeTrackColor: Colors.green,
                        onChanged: (_) => _toggleLiveGps(order),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
              ],
              Text(
                'Use Navigate for Google Maps directions. Advance Rider GPS updates your live tracker position along the route toward the customer.',
                style: GoogleFonts.figtree(fontSize: 11, color: muteCol),
              ),
              const SizedBox(height: 10),
              if (order.status == OrderStatus.outForDelivery)
                BrandButton(
                  label: isCOD
                      ? 'Complete & Collect ${peso(order.total)}'
                      : 'Complete Delivery',
                  isLoading: _isSubmitting,
                  onPressed: _isSubmitting
                      ? null
                      : () async {
                          setState(() => _isSubmitting = true);
                          try {
                            final driverUid =
                                ref.read(authProvider).profile?.uid ?? '';
                            await ref.read(driverProvider).completeDelivery(
                                  order.id,
                                  driverId: driverUid,
                                );
                            await ref.read(driverProvider).stopLiveGpsTracking();
                            if (!mounted) return;
                            setState(() {
                              _isLiveGpsSharing = false;
                              _activeOrderId = null;
                            });
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'Delivery completed! Earnings added to your wallet 🎉',
                                  ),
                                  backgroundColor: Colors.green,
                                ),
                              );
                            }
                          } catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Unable to complete delivery: $e'),
                                ),
                              );
                            }
                          } finally {
                            if (mounted) {
                              setState(() => _isSubmitting = false);
                            }
                          }
                        },
                )
              else if (order.status == OrderStatus.ready)
                BrandButton(
                  label: 'Pick Up & Start Delivery',
                  isLoading: _isSubmitting,
                  onPressed: _isSubmitting
                      ? null
                      : () async {
                          setState(() => _isSubmitting = true);
                          try {
                            final driverUid =
                                ref.read(authProvider).profile?.uid ?? '';
                            await ref.read(ordersProvider.notifier).advanceStatus(
                                  order.id,
                                  OrderStatus.outForDelivery,
                                  byDriver: true,
                                );
                            if (driverUid.isNotEmpty) {
                              await ref
                                  .read(userRepositoryProvider)
                                  .recordDriverDeliveryStart(driverUid, order.id);
                            }
                          } catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Unable to start delivery: $e'),
                                ),
                              );
                            }
                          } finally {
                            if (mounted) {
                              setState(() => _isSubmitting = false);
                            }
                          }
                        },
                )
              else
                const BrandButton(
                  label: 'Waiting for Kitchen to mark Ready',
                  onPressed: null,
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildReadyOrderCard(
    BuildContext context,
    Order o, {
    required Color cardBg,
    required Color lineCol,
    required Color inkCol,
    required Color muteCol,
    required String driverUid,
    required String driverName,
    required String? driverPhone,
  }) {
    final readyBranchLoc = (o.branchLat != null && o.branchLng != null)
        ? LatLng(o.branchLat!, o.branchLng!)
        : LocationService.defaultBranch.coordinates;
    final readyDestLoc = (o.deliveryLat != null && o.deliveryLng != null)
        ? LatLng(o.deliveryLat!, o.deliveryLng!)
        : LocationService.defaultCustomerCoordinates;
    final readyRoute =
        DeliveryEtaCalculator.estimateRouteFallback(readyBranchLoc, readyDestLoc);
    final readyDistanceKm = o.estimatedDistanceKm ?? readyRoute.distanceKm;
    final readyTravelMins =
        o.estimatedTravelMinutes ?? readyRoute.travelMinutes;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: lineCol),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  o.userName.isNotEmpty ? o.userName : 'Customer',
                  style: GoogleFonts.playfairDisplay(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: inkCol,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.green.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  '+₱45 Fee',
                  style: GoogleFonts.figtree(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Colors.green[800],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Address: ${o.address ?? 'Customer delivery point'}',
            style: GoogleFonts.figtree(fontSize: 12.5, color: muteCol),
          ),
          Text(
            '${o.items.length} items • ${o.payment.label} • ${readyDistanceKm.toStringAsFixed(1)} km (~$readyTravelMins mins)',
            style: GoogleFonts.figtree(fontSize: 12, color: muteCol),
          ),
          const SizedBox(height: 10),
          BrandButton(
            label: 'Out for Delivery',
            isLoading: _isSubmitting,
            onPressed: _isSubmitting
                ? null
                : () async {
                    setState(() => _isSubmitting = true);
                    try {
                      await ref.read(driverProvider).markOutForDelivery(
                            o.id,
                            driverId: driverUid,
                            driverName: driverName,
                            driverPhone: (driverPhone != null &&
                                    driverPhone.trim().isNotEmpty)
                                ? driverPhone.trim()
                                : null,
                          );
                      if (!mounted) return;
                      setState(() => _activeOrderId = o.id);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'Order for ${o.userName} is now Out for Delivery! Customer notified.',
                            ),
                          ),
                        );
                      }
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Unable to update status: $e'),
                          ),
                        );
                      }
                    } finally {
                      if (mounted) {
                        setState(() => _isSubmitting = false);
                      }
                    }
                  },
          ),
        ],
      ),
    );
  }
}
