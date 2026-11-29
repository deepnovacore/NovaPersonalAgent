import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

void registerDocumentFontLicense() {
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString(
      'assets/licenses/NovaDocumentSansSC-OFL.txt',
    );
    yield LicenseEntryWithLineBreaks(const ['Nova Document Sans SC'], text);
  });
  // MiniCPM-V's vision tower and image processing on iOS are ported from mlx-vlm.
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString('assets/licenses/mlx-vlm-MIT.txt');
    yield LicenseEntryWithLineBreaks(const ['mlx-vlm'], text);
  });
}
