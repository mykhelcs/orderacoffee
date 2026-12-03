import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/core/utils.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';

/// Prompts the user/staff/admin for a required cancellation reason and previews
/// automatic Sandbox refund eligibility (paid online orders only; never cash/unpaid).
Future<String?> showCancelOrderDialog(
  BuildContext context, {
  required Order order,
  bool isStaffOrAdmin = false,
}) {
  final presets = isStaffOrAdmin
      ? const [
          'Out of ingredients',
          'Customer requested cancellation',
          'Long wait time',
          'Kitchen equipment issue',
        ]
      : const [
          'Changed my mind',
          'Ordered wrong item',
          'Wait time is too long',
          'Wrong address / table',
        ];

  return showDialog<String>(
    context: context,
    builder: (ctx) {
      final controller = TextEditingController();
      String? errorText;

      return StatefulBuilder(
        builder: (ctx, setState) {
          final isPaidOnline = order.isEligibleForRefund;
          final alreadyRefunded = order.isRefundCompleted;

          return AlertDialog(
            title: Text(
              'Cancel Order ${order.shortCode}?',
              style: GoogleFonts.figtree(fontWeight: FontWeight.w800),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Cancelling ${order.userName.isNotEmpty ? "${order.userName}'s" : 'this'} ${order.type.value} order (${peso(order.total)}). Please select or enter a reason:',
                    style: GoogleFonts.figtree(fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  if (isPaidOnline)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.ok.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: AppColors.ok.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.currency_exchange_rounded,
                            size: 16,
                            color: AppColors.ok,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Paid via ${order.payment.label}: A refund of ${peso(order.total)} will be initiated automatically.',
                              style: GoogleFonts.figtree(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AppColors.ok,
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (alreadyRefunded)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        'Already refunded (${peso(order.refundAmount ?? order.total)}).',
                        style: GoogleFonts.figtree(
                          fontSize: 12,
                          color: AppColors.ok,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        order.payment == PaymentMethod.cash ||
                                order.payment == PaymentMethod.counter
                            ? 'Cash / counter order — no online refund needed.'
                            : 'Unpaid online order — no charge to refund.',
                        style: GoogleFonts.figtree(
                          fontSize: 12,
                          color: Colors.grey[600],
                        ),
                      ),
                    ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: presets.map((preset) {
                      return ActionChip(
                        label: Text(
                          preset,
                          style: GoogleFonts.figtree(fontSize: 11.5),
                        ),
                        onPressed: () {
                          controller.text = preset;
                          setState(() => errorText = null);
                        },
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: controller,
                    maxLines: 2,
                    textCapitalization: TextCapitalization.sentences,
                    onChanged: (_) {
                      if (errorText != null) {
                        setState(() => errorText = null);
                      }
                    },
                    decoration: InputDecoration(
                      labelText: 'Cancellation Reason *',
                      hintText: 'Why is this order being cancelled?',
                      errorText: errorText,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Keep'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: AppColors.bad),
                onPressed: () {
                  final reason = controller.text.trim();
                  if (reason.isEmpty) {
                    setState(
                      () => errorText = 'Please provide a cancellation reason.',
                    );
                    return;
                  }
                  Navigator.of(ctx).pop(reason);
                },
                child: const Text('Cancel Order'),
              ),
            ],
          );
        },
      );
    },
  );
}
