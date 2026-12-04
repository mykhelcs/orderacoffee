import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:orderacoffee/frontend/theme/theme.dart';
import 'package:orderacoffee/core/constants.dart';
import 'package:orderacoffee/core/utils.dart';
import 'package:orderacoffee/backend/models/cart_line.dart';
import 'package:orderacoffee/backend/models/menu_item.dart';
import 'package:orderacoffee/frontend/widgets/cup_icon.dart';
import '../auth/auth_provider.dart';
import '../cart/cart_provider.dart';

class ItemDetailSheet extends ConsumerStatefulWidget {
  const ItemDetailSheet({
    super.key,
    required this.item,
    this.editLine,
  });

  final MenuItem item;
  final CartLine? editLine;

  static Future<void> show(
    BuildContext context,
    MenuItem item, {
    CartLine? editLine,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ItemDetailSheet(
        item: item,
        editLine: editLine,
      ),
    );
  }

  @override
  ConsumerState<ItemDetailSheet> createState() => _ItemDetailSheetState();
}

class _ItemDetailSheetState extends ConsumerState<ItemDetailSheet> {
  late SizeOption _selectedSize;
  late MilkOption _selectedMilk;
  late int _selectedShots;
  late String _selectedSugar;
  late String? _selectedIce;
  late List<AddOnOption> _selectedAddOns;
  late int _qty;
  late TextEditingController _noteController;
  late bool _isFavorite;
  late ScrollController _scrollController;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    final edit = widget.editLine;

    // Initialize Size
    final defaultSizes = widget.item.options.sizes.isNotEmpty
        ? widget.item.options.sizes
        : const [
            SizeOption(label: 'Small', delta: -15),
            SizeOption(label: 'Medium', delta: 0),
            SizeOption(label: 'Large', delta: 25),
          ];
    _selectedSize = edit?.customizations.size ??
        defaultSizes.firstWhere((s) => s.label == 'Medium',
            orElse: () => defaultSizes.first);

    // Initialize Milk
    final defaultMilks = widget.item.options.milks.isNotEmpty
        ? widget.item.options.milks
        : const [
            MilkOption(label: 'Whole', delta: 0),
            MilkOption(label: 'Oat', delta: 30),
            MilkOption(label: 'Almond', delta: 30),
            MilkOption(label: 'Soy', delta: 20),
          ];
    _selectedMilk = edit?.customizations.milk ??
        defaultMilks.firstWhere(
            (m) => m.label == 'Whole' || m.label == 'Regular',
            orElse: () => defaultMilks.first);

    // Initialize Shots (Picture 2: 1, 2, 3)
    _selectedShots = edit?.customizations.shots ?? 2;

    // Initialize Sugar Level
    final sugarOptions = widget.item.options.sugar.isNotEmpty
        ? widget.item.options.sugar
        : kSugarLevels;
    _selectedSugar = edit?.customizations.sugar ??
        (sugarOptions.contains('100%') ? '100%' : sugarOptions.last);

    // Initialize Ice Level (for Iced Coffee / Cold Drinks)
    if (_isIcedDrink) {
      final iceOptions = widget.item.options.ice.isNotEmpty
          ? widget.item.options.ice
          : kIceLevels;
      _selectedIce = edit?.customizations.ice ??
          (iceOptions.contains('Regular') ? 'Regular' : iceOptions.last);
    } else {
      _selectedIce = edit?.customizations.ice;
    }

    // Initialize AddOns
    _selectedAddOns = List<AddOnOption>.from(edit?.customizations.addOns ?? []);

    _qty = edit?.qty ?? 1;
    _noteController = TextEditingController(text: edit?.note ?? '');

    final initialFavorites =
        ref.read(authProvider).profile?.favorites ?? const <String>[];
    _isFavorite = initialFavorites.contains(widget.item.id);
  }

  @override
  void dispose() {
    _noteController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  bool get _isDrink =>
      widget.item.options.sizes.isNotEmpty ||
      widget.item.category.contains('Coffee') ||
      widget.item.category == 'Non-Coffee';

  bool get _isIcedDrink =>
      widget.item.category.toLowerCase().contains('iced') ||
      widget.item.category.toLowerCase().contains('cold') ||
      widget.item.name.toLowerCase().contains('iced') ||
      widget.item.name.toLowerCase().contains('cold');

  double _calculateTotal() {
    if (!_isDrink) {
      return widget.item.basePrice * _qty;
    }
    double unitPrice =
        widget.item.basePrice + _selectedSize.delta + _selectedMilk.delta;
    for (final addOn in _selectedAddOns) {
      unitPrice += addOn.price;
    }
    return unitPrice * _qty;
  }

  Future<void> _handleToggleFavorite() async {
    setState(() => _isFavorite = !_isFavorite);
    await ref.read(authProvider.notifier).toggleFavorite(widget.item.id);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _isFavorite
                ? '${widget.item.name} added to Favorites'
                : '${widget.item.name} removed from Favorites',
          ),
          duration: const Duration(seconds: 1),
        ),
      );
    }
  }

  void _saveOrAddToCart() {
    final cust = CartCustomizations(
      size: _isDrink ? _selectedSize : null,
      milk: _isDrink ? _selectedMilk : null,
      shots: _isDrink ? _selectedShots : null,
      sugar: _isDrink ? _selectedSugar : null,
      ice: (_isDrink && _isIcedDrink) ? _selectedIce : null,
      addOns: _isDrink ? _selectedAddOns : const [],
    );

    final cartNotifier = ref.read(cartProvider.notifier);
    final cleanNote = _noteController.text.trim();

    if (widget.editLine != null) {
      cartNotifier.updateCustomizations(widget.editLine!.id, cust);
      cartNotifier.updateQty(widget.editLine!.id, _qty);
      cartNotifier.updateNote(widget.editLine!.id, cleanNote);
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cart updated')),
      );
    } else {
      cartNotifier.addLine(
        widget.item,
        cust,
        _qty,
        note: cleanNote,
      );
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${widget.item.name} added to cart')),
      );
    }
  }

  Widget _buildSectionTitle(String title, Color inkCol) {
    return Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 10),
      child: Text(
        title,
        style: GoogleFonts.figtree(
          fontSize: 14.5,
          fontWeight: FontWeight.w700,
          color: inkCol,
        ),
      ),
    );
  }

  Widget _buildPillOption({
    required Widget child,
    required bool isSelected,
    required VoidCallback onTap,
    required Color activeBg,
    required Color inactiveBg,
    required Color activeText,
    required Color inactiveText,
    required bool isDark,
  }) {
    final selectedGradient = isDark
        ? const LinearGradient(
            colors: [Color(0xFFE9BE91), Color(0xFFC8935E)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          )
        : const LinearGradient(
            colors: [Color(0xFF5A3722), Color(0xFF341D0F)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          );

    return AnimatedScale(
      scale: isSelected ? 1.03 : 1.0,
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutBack,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
            constraints: const BoxConstraints(minHeight: 32, minWidth: 38),
            decoration: BoxDecoration(
              color: isSelected ? null : inactiveBg,
              gradient: isSelected ? selectedGradient : null,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: isSelected
                    ? Colors.white.withValues(alpha: 0.25)
                    : activeBg.withValues(alpha: 0.14),
                width: 1,
              ),
              boxShadow: isSelected
                  ? [
                      BoxShadow(
                        color: activeBg.withValues(alpha: 0.32),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: isDark ? 0.15 : 0.03),
                        blurRadius: 4,
                        offset: const Offset(0, 1),
                      ),
                    ],
            ),
            child: child,
          ),
        ),
      ),
    );
  }

  Widget _buildFrostedCircleButton({
    required IconData icon,
    required Color iconColor,
    required VoidCallback onPressed,
  }) {
    return ClipOval(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Material(
          color: Colors.black.withValues(alpha: 0.28),
          shape: CircleBorder(
            side: BorderSide(
              color: Colors.white.withValues(alpha: 0.32),
              width: 1,
            ),
          ),
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            child: SizedBox(
              width: 38,
              height: 38,
              child: Icon(icon, color: iconColor, size: 20),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final bgCanvas =
        isDark ? const Color(0xFF1E1919) : const Color(0xFFFAF7F2);
    final cardBg = isDark ? AppColors.cardDark : Colors.white;
    final lineCol = isDark ? AppColors.lineDark : const Color(0xFFE8DFD5);
    final inkCol = isDark ? AppColors.inkDark : const Color(0xFF1B120C);
    final muteCol = isDark ? AppColors.muteDark : const Color(0xFF7A6D65);
    final activePillBg =
        isDark ? const Color(0xFFD4A373) : const Color(0xFF3B2314);
    final activePillText = isDark ? const Color(0xFF1B120C) : Colors.white;
    final inactivePillBg =
        isDark ? const Color(0xFF2C2425) : const Color(0xFFF5F1EB);
    final inactivePillText =
        isDark ? AppColors.inkDark : const Color(0xFF3B2314);

    final availableSizes = widget.item.options.sizes.isNotEmpty
        ? widget.item.options.sizes
        : const [
            SizeOption(label: 'Small', delta: -15),
            SizeOption(label: 'Medium', delta: 0),
            SizeOption(label: 'Large', delta: 25),
          ];

    final availableMilks = widget.item.options.milks.isNotEmpty
        ? widget.item.options.milks
        : const [
            MilkOption(label: 'Whole', delta: 0),
            MilkOption(label: 'Oat', delta: 30),
            MilkOption(label: 'Almond', delta: 30),
            MilkOption(label: 'Soy', delta: 20),
          ];

    final availableSugar = widget.item.options.sugar.isNotEmpty
        ? widget.item.options.sugar
        : kSugarLevels;

    final availableIce = widget.item.options.ice.isNotEmpty
        ? widget.item.options.ice
        : kIceLevels;

    final availableAddOns = widget.item.options.addOns.isNotEmpty
        ? widget.item.options.addOns
        : const [
            AddOnOption(label: 'Extra Shot', price: 40),
            AddOnOption(label: 'Vanilla Syrup', price: 25),
          ];

    return ClipRRect(
      borderRadius: BorderRadius.zero,
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.94,
        ),
        decoration: BoxDecoration(
          color: bgCanvas,
          borderRadius: BorderRadius.zero,
        ),
        child: Column(
          children: [
            // Scrollable Full-Bleed Hero + Customization Content with Floating Frosted Header
            Expanded(
              child: Stack(
                children: [
                  ListView(
                    padding: EdgeInsets.zero,
                    controller: _scrollController,
                    children: [
                      // Full-Bleed Hero Coffee Visual
                      SizedBox(
                        height: 225,
                        width: double.infinity,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (widget.item.imageUrl != null &&
                                widget.item.imageUrl!.isNotEmpty)
                              Image.network(
                                widget.item.imageUrl!,
                                width: double.infinity,
                                height: 225,
                                fit: BoxFit.cover,
                                loadingBuilder: (context, child, progress) {
                                  if (progress == null) return child;
                                  return Container(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: isDark
                                            ? const [
                                                Color(0xFF332620),
                                                Color(0xFF1E1714),
                                              ]
                                            : const [
                                                Color(0xFFF3E5D8),
                                                Color(0xFFE3C8AE),
                                              ],
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                      ),
                                    ),
                                    child: Center(
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        valueColor:
                                            AlwaysStoppedAnimation<Color>(
                                          activePillBg,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                                errorBuilder: (_, __, ___) => Container(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: isDark
                                          ? const [
                                              Color(0xFF3A2A22),
                                              Color(0xFF201714),
                                            ]
                                          : const [
                                              Color(0xFFF5E6D8),
                                              Color(0xFFE4C5A8),
                                            ],
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                    ),
                                  ),
                                  child: Center(
                                    child: CupIcon(size: 86, color: activePillBg),
                                  ),
                                ),
                              )
                            else
                              Container(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: isDark
                                        ? const [
                                            Color(0xFF3A2A22),
                                            Color(0xFF201714),
                                          ]
                                        : const [
                                            Color(0xFFF5E6D8),
                                            Color(0xFFE4C5A8),
                                          ],
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                  ),
                                ),
                                child: Center(
                                  child: CupIcon(size: 86, color: activePillBg),
                                ),
                              ),
                            // Glossy gradient overlay for contrast & depth
                            DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.black.withValues(alpha: 0.30),
                                    Colors.transparent,
                                    Colors.black.withValues(alpha: 0.22),
                                  ],
                                  stops: const [0.0, 0.45, 1.0],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                      // Overlapping Glossy Rounded Card
                      Transform.translate(
                        offset: const Offset(0, -24),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(22, 24, 22, 16),
                          decoration: BoxDecoration(
                            color: cardBg,
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(32),
                            ),
                            border: Border(
                              top: BorderSide(
                                color: Colors.white.withValues(
                                  alpha: isDark ? 0.10 : 0.85,
                                ),
                                width: 1.2,
                              ),
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(
                                  alpha: isDark ? 0.35 : 0.08,
                                ),
                                blurRadius: 18,
                                offset: const Offset(0, -6),
                              ),
                            ],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Drink Name & Price Row
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Text(
                                      widget.item.name,
                                      style: GoogleFonts.figtree(
                                        fontSize: 22,
                                        fontWeight: FontWeight.w800,
                                        color: inkCol,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: inactivePillBg,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Text(
                                      peso(widget.item.basePrice),
                                      style: GoogleFonts.figtree(
                                        fontSize: 16,
                                        fontWeight: FontWeight.w800,
                                        color: inkCol,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              // Description
                              Text(
                                widget.item.description,
                                style: GoogleFonts.figtree(
                                  fontSize: 13,
                                  color: muteCol,
                                  height: 1.35,
                                ),
                              ),

                              if (_isDrink) ...[
                                // ── SIZE SECTION ──────────────────────────────
                                _buildSectionTitle('Size', inkCol),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: availableSizes.map((s) {
                                    final isSelected =
                                        _selectedSize.label == s.label;
                                    String displayLabel = s.label;
                                    if (s.label == 'Small') displayLabel = 'S';
                                    if (s.label == 'Medium') displayLabel = 'M';
                                    if (s.label == 'Large') displayLabel = 'L';

                                    return _buildPillOption(
                                      isDark: isDark,
                                      child: Text(
                                        displayLabel,
                                        style: GoogleFonts.figtree(
                                          fontSize: 13,
                                          fontWeight: isSelected
                                              ? FontWeight.w700
                                              : FontWeight.w600,
                                          color: isSelected
                                              ? activePillText
                                              : inactivePillText,
                                        ),
                                      ),
                                      isSelected: isSelected,
                                      activeBg: activePillBg,
                                      inactiveBg: inactivePillBg,
                                      activeText: activePillText,
                                      inactiveText: inactivePillText,
                                      onTap: () =>
                                          setState(() => _selectedSize = s),
                                    );
                                  }).toList(),
                                ),

                                // ── MILK SECTION ──────────────────────────────
                                _buildSectionTitle('Milk', inkCol),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: availableMilks.map((m) {
                                    final isSelected =
                                        _selectedMilk.label == m.label;
                                    final displayLabel =
                                        m.label == 'Whole' ? 'Regular' : m.label;

                                    return _buildPillOption(
                                      isDark: isDark,
                                      child: Text(
                                        displayLabel,
                                        style: GoogleFonts.figtree(
                                          fontSize: 13,
                                          fontWeight: isSelected
                                              ? FontWeight.w700
                                              : FontWeight.w600,
                                          color: isSelected
                                              ? activePillText
                                              : inactivePillText,
                                        ),
                                      ),
                                      isSelected: isSelected,
                                      activeBg: activePillBg,
                                      inactiveBg: inactivePillBg,
                                      activeText: activePillText,
                                      inactiveText: inactivePillText,
                                      onTap: () =>
                                          setState(() => _selectedMilk = m),
                                    );
                                  }).toList(),
                                ),

                                // ── SHOTS SECTION ─────────────────────────────
                                _buildSectionTitle('Shots', inkCol),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: [1, 2, 3].map((shotCount) {
                                    final isSelected =
                                        _selectedShots == shotCount;
                                    return _buildPillOption(
                                      isDark: isDark,
                                      child: Text(
                                        '$shotCount',
                                        style: GoogleFonts.figtree(
                                          fontSize: 13,
                                          fontWeight: isSelected
                                              ? FontWeight.w700
                                              : FontWeight.w600,
                                          color: isSelected
                                              ? activePillText
                                              : inactivePillText,
                                        ),
                                      ),
                                      isSelected: isSelected,
                                      activeBg: activePillBg,
                                      inactiveBg: inactivePillBg,
                                      activeText: activePillText,
                                      inactiveText: inactivePillText,
                                      onTap: () => setState(
                                          () => _selectedShots = shotCount),
                                    );
                                  }).toList(),
                                ),

                                // ── SUGAR LEVEL SECTION ───────────────────────
                                _buildSectionTitle('Sweetness', inkCol),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: availableSugar.map((sugarLevel) {
                                    final isSelected =
                                        _selectedSugar == sugarLevel;
                                    return _buildPillOption(
                                      isDark: isDark,
                                      child: Text(
                                        sugarLevel,
                                        style: GoogleFonts.figtree(
                                          fontSize: 12.5,
                                          fontWeight: isSelected
                                              ? FontWeight.w700
                                              : FontWeight.w600,
                                          color: isSelected
                                              ? activePillText
                                              : inactivePillText,
                                        ),
                                      ),
                                      isSelected: isSelected,
                                      activeBg: activePillBg,
                                      inactiveBg: inactivePillBg,
                                      activeText: activePillText,
                                      inactiveText: inactivePillText,
                                      onTap: () => setState(
                                          () => _selectedSugar = sugarLevel),
                                    );
                                  }).toList(),
                                ),

                                // ── ICE LEVEL SECTION (Iced Drinks) ───────────
                                if (_isIcedDrink) ...[
                                  _buildSectionTitle('Ice Level', inkCol),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: availableIce.map((iceLevel) {
                                      final isSelected =
                                          _selectedIce == iceLevel;
                                      return _buildPillOption(
                                        isDark: isDark,
                                        child: Text(
                                          iceLevel,
                                          style: GoogleFonts.figtree(
                                            fontSize: 12.5,
                                            fontWeight: isSelected
                                                ? FontWeight.w700
                                                : FontWeight.w600,
                                            color: isSelected
                                                ? activePillText
                                                : inactivePillText,
                                          ),
                                        ),
                                        isSelected: isSelected,
                                        activeBg: activePillBg,
                                        inactiveBg: inactivePillBg,
                                        activeText: activePillText,
                                        inactiveText: inactivePillText,
                                        onTap: () => setState(
                                            () => _selectedIce = iceLevel),
                                      );
                                    }).toList(),
                                  ),
                                ],

                        // ── EXTRA SECTION (Picture 2 Checkboxes) ─────────────
                        _buildSectionTitle('Extra', inkCol),
                        ...availableAddOns.map((addon) {
                          final isChecked = _selectedAddOns.any((a) =>
                              a.label.toLowerCase() ==
                              addon.label.toLowerCase());

                          return Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: InkWell(
                              onTap: () {
                                setState(() {
                                  if (isChecked) {
                                    _selectedAddOns.removeWhere((a) =>
                                        a.label.toLowerCase() ==
                                        addon.label.toLowerCase());
                                  } else {
                                    _selectedAddOns.add(addon);
                                  }
                                });
                              },
                              borderRadius: BorderRadius.circular(10),
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 4),
                                child: Row(
                                  children: [
                                    // Custom rounded checkbox (Picture 2)
                                    Container(
                                      width: 22,
                                      height: 22,
                                      decoration: BoxDecoration(
                                        color: isChecked
                                            ? activePillBg
                                            : Colors.transparent,
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color:
                                              isChecked ? activePillBg : lineCol,
                                          width: 1.5,
                                        ),
                                      ),
                                      child: isChecked
                                          ? Icon(Icons.check,
                                              size: 16, color: activePillText)
                                          : null,
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Text(
                                        addon.label,
                                        style: GoogleFonts.figtree(
                                          fontSize: 14.5,
                                          fontWeight: FontWeight.w500,
                                          color: inkCol,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      peso(addon.price),
                                      style: GoogleFonts.figtree(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: muteCol,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        }),
                      ],

                      // ── SPECIAL INSTRUCTIONS / NOTE ───────────────────────
                      _buildSectionTitle('Special Instructions', inkCol),
                      Container(
                        decoration: BoxDecoration(
                          color: inactivePillBg,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: lineCol),
                        ),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 2),
                        child: TextField(
                          controller: _noteController,
                          maxLines: 2,
                          style: GoogleFonts.figtree(
                            fontSize: 13.5,
                            color: inkCol,
                          ),
                          decoration: InputDecoration(
                            hintText:
                                'E.g. Extra hot, less foam, oat milk on the side...',
                            hintStyle: GoogleFonts.figtree(
                              fontSize: 13,
                              color: muteCol,
                            ),
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                          ),
                        ),
                      ),

                      const SizedBox(height: 16),
                    ],
                  ),
                ),
                      ),
                    ],
                  ),

                  // Floating Frosted Top Header Row (fades on scroll)
                  Positioned(
                    top: 12,
                    left: 14,
                    right: 14,
                    child: AnimatedBuilder(
                      animation: _scrollController,
                      builder: (context, child) {
                        final opacity = _scrollController.hasClients && _scrollController.offset > 100 ? 0.0 : 1.0;
                        return AnimatedOpacity(
                          opacity: opacity,
                          duration: const Duration(milliseconds: 300),
                          child: child,
                        );
                      },
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _buildFrostedCircleButton(
                            icon: Icons.arrow_back_rounded,
                            iconColor: Colors.white,
                            onPressed: () => Navigator.pop(context),
                          ),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(20),
                            child: BackdropFilter(
                              filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.28),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.32),
                                  ),
                                ),
                                child: Text(
                                  'Customize',
                                  style: GoogleFonts.figtree(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          _buildFrostedCircleButton(
                            icon: _isFavorite
                                ? Icons.favorite_rounded
                                : Icons.favorite_border_rounded,
                            iconColor: _isFavorite
                                ? const Color(0xFFFF6B6B)
                                : Colors.white,
                            onPressed: _handleToggleFavorite,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // ── GLOSSY DOCKED BOTTOM BAR ──────────────────────────────────────
            Container(
              padding: EdgeInsets.fromLTRB(
                20,
                12,
                20,
                16 + MediaQuery.of(context).viewInsets.bottom,
              ),
              decoration: BoxDecoration(
                color: cardBg,
                border: Border(
                  top: BorderSide(color: lineCol.withValues(alpha: 0.5)),
                ),
              ),
              child: Row(
                children: [
                  // Compact Quantity Stepper pill [- 1 +]
                  Container(
                    height: 44,
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(
                      color: inactivePillBg,
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(
                        color: activePillBg.withValues(alpha: 0.14),
                      ),
                    ),
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.remove, size: 17),
                          color: inkCol,
                          onPressed: () {
                            if (_qty > 1) {
                              setState(() => _qty--);
                            }
                          },
                        ),
                        Text(
                          '$_qty',
                          style: GoogleFonts.figtree(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: inkCol,
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.add, size: 17),
                          color: inkCol,
                          onPressed: () => setState(() => _qty++),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  // Glossy Playful Add to Cart Pill CTA
                  Expanded(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: isDark
                            ? const LinearGradient(
                                colors: [
                                  Color(0xFFE9BE91),
                                  Color(0xFFC8935E),
                                ],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              )
                            : const LinearGradient(
                                colors: [
                                  Color(0xFF5A3722),
                                  Color(0xFF341D0F),
                                ],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.25),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: activePillBg.withValues(alpha: 0.35),
                            blurRadius: 12,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Material(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(22),
                        child: InkWell(
                          onTap: _saveOrAddToCart,
                          borderRadius: BorderRadius.circular(22),
                          child: Container(
                            height: 44,
                            padding:
                                const EdgeInsets.symmetric(horizontal: 12),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Flexible(
                                  child: Text(
                                    widget.editLine != null
                                        ? 'Save Changes'
                                        : 'Add to Cart',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.figtree(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: activePillText,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  peso(_calculateTotal()),
                                  maxLines: 1,
                                  style: GoogleFonts.figtree(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: activePillText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
