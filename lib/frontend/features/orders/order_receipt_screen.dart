import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/services/receipt_email_service.dart';
import 'orders_provider.dart';

class OrderReceiptScreen extends ConsumerWidget {
  final String orderId;

  const OrderReceiptScreen({
    required this.orderId,
    super.key,
  });

  Future<void> _promptEmailReceipt(
    BuildContext context,
    WidgetRef ref,
    Order order,
  ) async {
    final sentTo = order.isReceiptEmailed
        ? order.receiptSentTo!.trim()
        : (ReceiptEmailService.sentRecipientFor(order.id) ?? '').trim();
    final initial =
        sentTo.isNotEmpty ? sentTo : (order.userEmail ?? '').trim();
    final ctrl = TextEditingController(text: initial);
    String? errorText;

    final action = await showDialog<({String email, bool openMailClient})>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: const Text('Email Order Receipt'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Send a copy of your official CafeGO receipt to your email address:',
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: ctrl,
                    keyboardType: TextInputType.emailAddress,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText: 'Recipient Email',
                      hintText: 'you@example.com',
                      errorText: errorText,
                      prefixIcon: const Icon(Icons.email_outlined),
                    ),
                    onChanged: (_) {
                      if (errorText != null) {
                        setDialogState(() => errorText = null);
                      }
                    },
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: () {
                    final email = ctrl.text.trim();
                    if (email.isEmpty || !email.contains('@')) {
                      setDialogState(
                        () => errorText = 'Enter a valid email address',
                      );
                      return;
                    }
                    Navigator.of(ctx).pop(
                      (email: email, openMailClient: true),
                    );
                  },
                  child: const Text('Open in Mail App'),
                ),
                FilledButton(
                  onPressed: () {
                    final email = ctrl.text.trim();
                    if (email.isEmpty || !email.contains('@')) {
                      setDialogState(
                        () => errorText = 'Enter a valid email address',
                      );
                      return;
                    }
                    Navigator.of(ctx).pop(
                      (email: email, openMailClient: false),
                    );
                  },
                  child: const Text('Send Receipt'),
                ),
              ],
            );
          },
        );
      },
    );

    if (action == null || !context.mounted) return;
    final result = await ref.read(ordersProvider.notifier).sendOrderReceiptEmail(
          order,
          recipientEmail: action.email,
          openMailClient: action.openMailClient,
        );
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          result.sent
              ? 'Receipt sent to ${result.recipientEmail}!'
              : (result.errorMessage ??
                  'Could not send receipt email. Check address and try again.'),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final orderAsync = ref.watch(singleOrderStreamProvider(orderId));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Order Receipt'),
        centerTitle: true,
      ),
      body: orderAsync.when(
        data: (order) {
          if (order == null) {
            return Center(
              child: Text(
                'Order not found',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
            );
          }
          final dateStr = order.createdAt != null
              ? DateFormat('MMM dd, yyyy • hh:mm a').format(order.createdAt!)
              : '';
          final subtotalVal = order.subtotal ?? order.computedSubtotal;

          return SingleChildScrollView(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Order ID & Status
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.brown.shade50,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Order ${order.shortCode}',
                        style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: Colors.brown.shade800,
                            ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Status: ${order.customerStatusLabel.toUpperCase()}',
                        style: TextStyle(
                          fontSize: 16,
                          color: _getStatusColor(order.status),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Payment: ${order.payment.label} • ${order.paymentStatus.value.toUpperCase()}',
                        style: TextStyle(
                          fontSize: 13.5,
                          color: order.paymentStatus == PaymentStatus.paid
                              ? Colors.green.shade700
                              : Colors.orange.shade800,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (dateStr.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Ordered on: $dateStr',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 24),

                // Items Section
                Text(
                  'Items',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 12),
                ...order.items.map(
                  (item) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.name,
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              Text(
                                'x${item.qty}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                        Text(
                          '₱${item.total.toStringAsFixed(2)}',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                ),
                const Divider(height: 24),

                // Pricing Summary
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8.0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Subtotal:'),
                      Text('₱${subtotalVal.toStringAsFixed(2)}'),
                    ],
                  ),
                ),
                if (order.deliveryFee > 0)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Delivery Fee:'),
                        Text('₱${order.deliveryFee.toStringAsFixed(2)}'),
                      ],
                    ),
                  ),
                if (order.discount > 0)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Discount:'),
                        Text('-₱${order.discount.toStringAsFixed(2)}'),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12.0),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Total:',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                      ),
                      Text(
                        '₱${order.total.toStringAsFixed(2)}',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                              color: Colors.brown.shade700,
                            ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),

                // Branch & Fulfillment Info
                if (order.branchName != null ||
                    order.branchId != null ||
                    order.tableNo != null ||
                    order.pickupTime != null ||
                    order.address != null)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Fulfillment & Branch',
                        style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                      ),
                      const SizedBox(height: 8),
                      if (order.branchName != null || order.branchId != null)
                        Text(
                          order.branchName ?? order.branchId ?? '',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      Text(
                        order.type == OrderType.dineIn
                            ? 'Dine-In • ${order.tableNo ?? 'Open Seating'}${order.serveware != null ? ' (${order.serveware})' : ''}'
                            : order.type == OrderType.pickup
                                ? 'Pickup • ${order.pickupTime ?? 'ASAP'}'
                                : 'Delivery • ${order.address ?? ''}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      const SizedBox(height: 24),
                    ],
                  ),

                // Email Receipt Status Banner (never claims sent before actual delivery)
                Builder(
                  builder: (context) {
                    final emailedTo = order.isReceiptEmailed
                        ? order.receiptSentTo!.trim()
                        : (ReceiptEmailService.sentRecipientFor(order.id) ?? '')
                            .trim();
                    final isPaid = order.paymentStatus == PaymentStatus.paid;

                    if (emailedTo.isNotEmpty) {
                      final sentAtStr = order.receiptSentAt != null
                          ? ' • ${DateFormat('hh:mm a').format(order.receiptSentAt!)}'
                          : '';
                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.green.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.green.shade200),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.mark_email_read_outlined,
                              size: 18,
                              color: Colors.green.shade800,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Receipt emailed to $emailedTo$sentAtStr',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.green.shade800,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }

                    if (!isPaid) {
                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.orange.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.orange.shade200),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.schedule_outlined,
                              size: 18,
                              color: Colors.orange.shade800,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Payment pending — email receipt will be available once payment is confirmed.',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.orange.shade900,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }

                    return Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.brown.shade50,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: Colors.brown.shade200),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.mail_outline_rounded,
                            size: 18,
                            color: Colors.brown.shade700,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Receipt not emailed yet. Tap below to send a copy.',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Colors.brown.shade800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                const SizedBox(height: 16),

                // Action Buttons
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: order.paymentStatus == PaymentStatus.paid
                        ? () => _promptEmailReceipt(context, ref, order)
                        : null,
                    icon: const Icon(Icons.email_outlined),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                    ),
                    label: Text(
                      order.paymentStatus == PaymentStatus.paid
                          ? ((order.isReceiptEmailed ||
                                  (ReceiptEmailService.sentRecipientFor(
                                              order.id) ??
                                          '')
                                      .isNotEmpty)
                              ? 'Resend Email Receipt'
                              : 'Email Receipt')
                          : 'Complete Payment to Email Receipt',
                    ),
                  ),
                ),
                if (order.type != OrderType.pickup) ...[
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton(
                      onPressed: () => context.go('/order/${order.id}'),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      child: const Text('Track Live Order'),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: () => context.go('/orders'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.brown.shade700,
                      padding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                    child: const Text(
                      'Done',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, stack) => Center(
          child: Text('Error loading order: $err'),
        ),
      ),
    );
  }

  Color _getStatusColor(OrderStatus status) {
    switch (status) {
      case OrderStatus.received:
      case OrderStatus.preparing:
        return Colors.orange;
      case OrderStatus.ready:
      case OrderStatus.completed:
        return Colors.green;
      case OrderStatus.outForDelivery:
        return Colors.blue;
      case OrderStatus.cancelled:
        return Colors.red;
    }
  }
}
