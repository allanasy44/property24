import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

class MarketNavigation extends StatelessWidget {
  const MarketNavigation({
    required this.selected,
    required this.onSelected,
    super.key,
  });

  final String selected;
  final ValueChanged<String> onSelected;

  static const _markets = [
    ('Homes', 'properties', CupertinoIcons.house_fill),
    ('Stays', 'stays', CupertinoIcons.bed_double_fill),
    ('Venues', 'venues', CupertinoIcons.building_2_fill),
    ('Services', 'services', CupertinoIcons.wrench_fill),
    ('Jobs', 'jobs', CupertinoIcons.briefcase_fill),
  ];

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 42,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 1),
        itemCount: _markets.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (context, index) => _item(index),
      ),
    );
  }

  Widget _item(int index) {
    final (label, value, icon) = _markets[index];
    final isSelected = selected == value;
    return Semantics(
      button: true,
      selected: isSelected,
      label: label,
      child: Material(
        color: isSelected ? const Color(0xff12285c) : AppTheme.bgCard,
        borderRadius: BorderRadius.circular(99),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onSelected(value),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            constraints: const BoxConstraints(minHeight: 38),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(99),
              border: Border.all(
                color: isSelected ? const Color(0xff12285c) : AppTheme.border,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: isSelected ? Colors.white : AppTheme.accent,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(
                    color: isSelected ? Colors.white : AppTheme.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
