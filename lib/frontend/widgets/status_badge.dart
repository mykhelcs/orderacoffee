import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/core/constants.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';

/// Semantic status pill aligned to `Received → Preparing → Ready → Completed`.
class StatusBadge extends StatelessWidget {
  const StatusBadge({
    super.key,
    required this.status,
    this.customLabel,
    this.isPendingPayment = false,
  });

  final OrderStatus status;
  final String? customLabel;
  final bool isPendingPayment;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final text = customLabel ?? kOrderLabels[status.value] ?? status.value;

    final (Color bg, Color fg, Color? borderCol) = switch (status) {
      OrderStatus.cancelled => (
          AppColors.bad.withValues(alpha: 0.14),
          AppColors.bad,
          AppColors.bad.withValues(alpha: 0.35),
        ),
      OrderStatus.received when isPendingPayment => (
          AppColors.warn.withValues(alpha: 0.16),
          isDark ? const Color(0xFFFBBF24) : const Color(0xFF92400E),
          AppColors.warn.withValues(alpha: 0.4),
        ),
      OrderStatus.received => (
          AppColors.brandLight.withValues(alpha: isDark ? 0.28 : 0.12),
          isDark ? AppColors.brandDark : AppColors.brandLight,
          null,
        ),
      OrderStatus.preparing => (
          AppColors.crema.withValues(alpha: 0.22),
          isDark ? const Color(0xFFF4C58C) : const Color(0xFF5C3409),
          AppColors.crema.withValues(alpha: 0.45),
        ),
      OrderStatus.ready => (
          AppColors.ok.withValues(alpha: 0.16),
          isDark ? const Color(0xFF81C784) : AppColors.ok,
          AppColors.ok.withValues(alpha: 0.4),
        ),
      OrderStatus.outForDelivery => (
          const Color(0xFF0284C7).withValues(alpha: 0.16),
          isDark ? const Color(0xFF7DD3FC) : const Color(0xFF0369A1),
          const Color(0xFF0284C7).withValues(alpha: 0.4),
        ),
      OrderStatus.completed => (
          (isDark ? Colors.white : Colors.black).withValues(alpha: 0.08),
          isDark ? AppColors.muteDark : AppColors.muteLight,
          null,
        ),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(99),
        border: borderCol != null ? Border.all(color: borderCol) : null,
      ),
      child: Text(
        text,
        style: GoogleFonts.figtree(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }
}
