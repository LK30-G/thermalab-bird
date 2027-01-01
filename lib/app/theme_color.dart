import 'dart:ui';

enum AppThemeColor {
  iceBlue(
    'Optical Ice Blue',
    'Cool and clear for everyday use',
    Color(0xFF7CC4FA),
    Color(0xFF12263A),
    Color(0xFF4896D2),
  ),
  auroraMint(
    'Aurora Mint',
    'Fresh green with a soft glow',
    Color(0xFF5EEAD4),
    Color(0xFF0E2A28),
    Color(0xFF33A89C),
  ),
  leicaSilver(
    'Leica Silver',
    'Neutral silver with strong contrast',
    Color(0xFFE8ECF2),
    Color(0xFF262930),
    Color(0xFF9AA3B2),
  ),
  thermalCoral(
    'Thermal Coral',
    'Warm orange makes controls stand out',
    Color(0xFFFF7A59),
    Color(0xFF331914),
    Color(0xFFCC5B40),
  ),
  softIris(
    'Soft Iris',
    'Soft lavender for a calmer display',
    Color(0xFFB49BFF),
    Color(0xFF221A38),
    Color(0xFF8369CC),
  );

  const AppThemeColor(
    this.label,
    this.description,
    this.accent,
    this.tonal,
    this.border,
  );
  final String label;
  final String description;
  final Color accent;
  final Color tonal;
  final Color border;
}
