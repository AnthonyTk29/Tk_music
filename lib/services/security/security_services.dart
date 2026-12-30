import 'package:tk_music/core/platform.dart';
import 'package:tk_music/services/security/android_security_platform.dart';
import 'package:tk_music/services/security/desktop_security_platform.dart';
import 'package:tk_music/services/security/security_platform.dart';

/// La implementación de la revisión de seguridad para este dispositivo.
SecurityPlatform createSecurityPlatform() =>
    isDesktopPlatform ? DesktopSecurityPlatform() : AndroidSecurityPlatform();
