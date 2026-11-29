import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:orderacoffee/core/constants.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';
import 'package:orderacoffee/backend/models/order.dart';

class StatusBadge extends StatelessWidget {
  const StatusBadge({
    super.key,
    required this.status,
    this.customLabel,
  });

  final OrderStatus status;
  final String? customLabel;

  @override
  Widget build(BuildContext context) {
    final text = customLabel ?? kOrderLabels[status.name] ?? status.name;

    final isCancelled = status == OrderStatus.cancelled;
    final bg = isCancelled ? AppColors.bad.withValues(alpha: 0.15) : AppColors.crema;
    final fg = isCancelled ? AppColors.bad : const Color(0xFF3A2A00);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        text,
        style: GoogleFonts.figtree(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: fg,
        ),
      ),
    );
  }
}
