import 'package:flutter/material.dart';

/// Logo de la app: el ícono real de auriculares, con una sombra azul
/// suave para que se despegue del fondo.
class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 96});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF3FD3FF).withValues(alpha: 0.55),
            blurRadius: size * 0.28,
            spreadRadius: size * 0.02,
          ),
          BoxShadow(
            color: const Color(0xFF1046D6).withValues(alpha: 0.50),
            blurRadius: size * 0.42,
            offset: Offset(0, size * 0.08),
          ),
        ],
      ),
      child: ClipOval(
        child: Image.asset(
          'assets/logo/app_icon.png',
          width: size,
          height: size,
          filterQuality: FilterQuality.medium,
        ),
      ),
    );
  }
}
