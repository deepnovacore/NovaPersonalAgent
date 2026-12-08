import 'package:flutter/widgets.dart';

import 'components.dart';
import 'theme.dart';

/// The bundled logo file for each provider id, `assets/providers/<file>.png`.
/// One brand shares one picture across its sites and plans. The marks are the
/// providers' own; see docs/ASSET_PUBLICATION.md.
const providerLogoFiles = <String, String>{
  'openai': 'openai',
  'gemini': 'gemini',
  'anthropic': 'anthropic',
  'openrouter': 'openrouter',
  'xai': 'xai',
  'groq': 'groq',
  'mistral': 'mistral',
  'deepseek': 'deepseek',
  'deepseek-account': 'deepseek',
  'qwen': 'qwen',
  'bailian-coding': 'qwen',
  'moonshot-cn': 'moonshot',
  'moonshot-global': 'moonshot',
  'kimi-coding': 'moonshot',
  'zhipu': 'zhipu',
  'zhipu-coding': 'zhipu',
  'zai-coding': 'zhipu',
  'minimax': 'minimax',
  'minimax-global': 'minimax',
  'opencode-go': 'opencode',
  'commandcode': 'commandcode',
  'stepfun': 'stepfun',
  'ark': 'ark',
  'ark-coding': 'ark',
  'volcengine': 'ark',
  'hunyuan': 'hunyuan',
  'qianfan': 'qianfan',
  'siliconflow': 'siliconflow',
  'together': 'together',
  'elevenlabs': 'elevenlabs',
};

/// A provider's logo as an app-icon tile, or its first letter on grey when
/// no logo is bundled for [presetId].
class ProviderLogo extends StatelessWidget {
  const ProviderLogo(this.presetId, {super.key, this.name, this.size = 30});

  final String? presetId;

  /// Supplies the fallback letter; the id is used when absent.
  final String? name;
  final double size;

  static String? assetFor(String? presetId) =>
      switch (providerLogoFiles[presetId]) {
        final file? => 'assets/providers/$file.png',
        null => null,
      };

  @override
  Widget build(BuildContext context) {
    final asset = assetFor(presetId);
    if (asset != null) {
      // The opaque white artwork fills the tile and would hide the hairline
      // AppIconTile draws beneath it, so the hairline is drawn on top here.
      return DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(size * .225),
            side: const BorderSide(
              color: Color(0xffdde2ea),
              strokeAlign: BorderSide.strokeAlignInside,
            ),
          ),
        ),
        child: AppIconTile(
          color: const Color(0xffffffff),
          size: size,
          glyph: 1,
          child: Image.asset(
            asset,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
          ),
        ),
      );
    }
    final source = (name ?? presetId ?? '').trim();
    final letter = source.isEmpty ? '?' : source.characters.first.toUpperCase();
    return AppIconTile(
      color: Nova.inset,
      size: size,
      child: FittedBox(
        child: Text(
          letter,
          style: TextStyle(color: Nova.text, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}
