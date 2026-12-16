# Character and IP publication policy

Generic character selection, state-machine and rendering capabilities can be public. A concrete character and its assets require a separate publication decision.

- New and unreviewed assets default to confidential. Public release requires recorded approval for specific files and versions.
- Review covers names, character registration/defaults, source portraits, animation clips, derived images, prompts, examples, test fixtures, documentation, screenshots and installer contents.
- Do not copy internal catalogues, character identifiers, approval discussions or private media links into a public repository or PR.
- Public builds must register only approved public assets. An empty character library is valid; do not insert an unreviewed sample to fill it.
- New outfits, animations and other derivatives inherit the source asset's classification until separately reviewed.
- Review the exact outgoing commits and their reachable history, not just the current working tree. Hiding a UI entry, adding an ignore rule, or deleting a file at the branch tip does not remove historical content.
- Work from public ancestry. Never publish a private branch after deleting its private files. Inspect the resulting source and release artifact before distribution.

This policy does not change runtime behavior or add bundled characters. A checklist is not a technical guarantee against every accidental publication; maintainers must also run their approved asset audit and review the results.

## Approved default media

On 2026-10-19, the project owner explicitly approved the following exact versions for inclusion in public `v1.0.0dev` source. The integration preserves these files unchanged. This records source publication approval; it does not initiate a push, package release or deployment. New derivatives require separate review.

| File | SHA-256 |
| --- | --- |
| ~~`clients/desktop/src/main/nova-avatar.png`~~ (replaced on 2026-12-08 by the mobile Nova still, see "Redrawn Nova and persona templates") | `06d05cefc061a8f30d154f8a10e4c564d5c703f8d689f657c99d81e522b32469` |
| `clients/desktop/src/renderer/assets/nova-idle.mp4` | `25ae979111e3334a8f08d54e7eb65b18c307834c506f8ae65e7cf7b9ee3ff33c` |
| `clients/flutter/packages/nova_audio/android/src/main/res/drawable-nodpi/nova_orb_avatar.png` | `77fce72aae44c5da545f146c5a1162a05ccf13ed606f0c248e417400354fd1cf` |
| `clients/flutter/packages/nova_audio/ios/nova_audio/Sources/nova_audio/Resources/nova_orb_avatar.png` (identical copy) | `77fce72aae44c5da545f146c5a1162a05ccf13ed606f0c248e417400354fd1cf` |
| `clients/flutter/assets/pets/nova.png` (identical copy for the mobile pet avatar; same bytes, no new derivative) | `77fce72aae44c5da545f146c5a1162a05ccf13ed606f0c248e417400354fd1cf` |

The mobile pet avatar asset added on 2026-10-27 is a byte-identical copy of the approved `nova_orb_avatar.png` above, registered as the Flutter default avatar and recorded here without re-encoding. It introduces no new character, outfit or animation, so the 2026-10-19 approval continues to cover these exact bytes. Users may replace the avatar locally with their own photo; that local file is never bundled, uploaded or synced.

The owner also explicitly approved the following five UI regression screenshots on 2026-10-19. They contain generic controls and synthetic test copy, with no character media or organization data.

| File | SHA-256 |
| --- | --- |
| `clients/flutter/test/goldens/chat-settings.png` | `bfb4686b1c3bfd5d213d58381a024965e15f8ce9fdcc88ce784bd10cb2c59330` |
| `clients/flutter/test/goldens/chat-home-empty.png` | `e2d50403d7c67fa45bdf6ba1ddf37a704cf3ff1166416b31f7cf19579c65103e` |
| `clients/flutter/test/goldens/chat-home.png` | `83560c8d249fb7102d43690edc059f0f3322eab017e20174c30124127cea14fc` |
| `clients/flutter/test/goldens/chat-conversation.png` | `2067fa863ecdf3910e979c3b8a353eda7a6876a113ba1fe65c44a8ebac212f0f` |
| `clients/flutter/test/goldens/workbench-nova.png` | `e2d50403d7c67fa45bdf6ba1ddf37a704cf3ff1166416b31f7cf19579c65103e` |

## Generic UI screenshot review (2026-10-24)

For the requested v1.0.0dev integration push, the following widget-test screenshots were visually reviewed. They contain generic controls and synthetic test text, with no character media or organization data. This is source screenshot review, not physical-device acceptance. The approved character media above remain byte-for-byte unchanged.

| File | SHA-256 |
| --- | --- |
| `clients/flutter/test/goldens/chat-conversation.png` | `d59353f189a44f7c7daaf68e44e89dac6071f7454b6339d3e876fb5c5907510b` |
| `clients/flutter/test/goldens/chat-home-empty.png` | `ae2c31b8a509e39411100d5fad7f2c51b80aad9751413919168c0fa9c816560e` |
| `clients/flutter/test/goldens/chat-home.png` | `6bb0b56a194968bb551829fa69a7a43287e5d515dd692f0b305776242bf79457` |
| `clients/flutter/test/goldens/chat-settings.png` | `a01f14158740e3d105940d5d93b682b18d6f184ae365d8b48fb003e43da92d0b` |
| `clients/flutter/test/goldens/chat-task-draft.png` | `4d348ce713b62157f61272c67a65263c31252b5e875d8fdee4bcb01a88271f45` |
| `clients/flutter/test/goldens/chat-tasks.png` | `b23eff5ae2da3f6c97f00b11caffcfe661c0f5d6c8807f9c35460145838c340e` |
| `clients/flutter/test/goldens/workbench-nova.png` | `ae2c31b8a509e39411100d5fad7f2c51b80aad9751413919168c0fa9c816560e` |

## UI polish screenshots (2026-10-27, pending owner review)

The UI review polish merges the approved Nova avatar with the "Nova" app-bar title, removes the separate body avatar, and adds a pet-avatar settings sheet plus a "Pet avatar" settings row. The following widget-test goldens were regenerated from the same synthetic fixtures with the documented `flutter test --update-goldens` mechanism. They now contain the approved character media recorded above (no new character, outfit, animation or derivative) plus generic controls and synthetic copy, with no organization data. These exact versions are **pending the project owner's screenshot review** before any push that includes them; the previously reviewed versions remain listed above for history.

| File | SHA-256 |
| --- | --- |
| `clients/flutter/test/goldens/chat-conversation.png` | `9071d3de054667d870eb27c41bd6abf1e31d9f0df25a5ea570e9cf74d47899df` |
| `clients/flutter/test/goldens/chat-home-empty.png` | `12b07d016419c2101023c99674a358353ea70cba2f8538a54d6ab99b57f85388` |
| `clients/flutter/test/goldens/chat-settings.png` | `2613180a6a7c6c07891102ed44a3109e0fb94f64f0e0fd3a834f0d3ac2ffef5d` |
| `clients/flutter/test/goldens/chat-task-draft.png` | `4d348ce713b62157f61272c67a65263c31252b5e875d8fdee4bcb01a88271f45` |
| `clients/flutter/test/goldens/chat-tasks.png` | `5aee5f3acbe7d9790a7377d53fa4fd7c5074e6de626d6eb880cc5e89a4215060` |
| `clients/flutter/test/goldens/workbench-nova.png` | `12b07d016419c2101023c99674a358353ea70cba2f8538a54d6ab99b57f85388` |

`chat-tasks.png` also reflects the Tasks-tab restyle (Tasks/Schedules segmented control, Today/Earlier sections and session-duration labels) added in the same polish pass; the fixture text is still synthetic and no character or organization data was added.

`chat-home-empty.png` and `workbench-nova.png` share a hash because both capture the same empty Nova chat screen. `chat-task-draft.png` matches the 2026-10-19 approved version again: the task chat has no pet avatar in its app bar, and the old body avatar is gone. The pet avatar photo library permission string in `clients/flutter/ios/Runner/Info.plist` is generic; user-chosen photos stay in the app-support directory and are never bundled or synced.

## Mobile document font feasibility review (2026-11-04; not bundled)

Historical pre-bake feasibility record (superseded for new images by the exact
subset approval below): the earlier document acceptance fixture downloaded a
public upstream font only into its isolated test workspace; no font or derivative is added to source, defaults or
packages by this change. This is licence/compatibility evidence, **not owner
publication approval** for a future bundled subset.

- Source: Google Fonts commit `2fe1e8c6b137fb13041a7cfca6fdcd8a910ea4dc`,
  [`ofl/notosanssc/NotoSansSC[wght].ttf`](https://github.com/google/fonts/blob/2fe1e8c6b137fb13041a7cfca6fdcd8a910ea4dc/ofl/notosanssc/NotoSansSC%5Bwght%5D.ttf).
- Name/version read from the font's name table: Noto Sans SC Thin;
  `Version 2.004-H2;hotconv 1.0.118;makeotfexe 2.5.65603` (variable TrueType).
- Original bytes: 17,772,300; SHA-256
  `a3041811a78c361b1de50f953c805e0244951c21c5bd412f7232ef0d899af0da`.
- Licence: [OFL.txt at the same commit](https://github.com/google/fonts/blob/2fe1e8c6b137fb13041a7cfca6fdcd8a910ea4dc/ofl/notosanssc/OFL.txt),
  SHA-256 `1c05c68c34f9708415aada51f17e1b0092d2cea709bf4a94cd38114f9e73d7d9`.
  Reviewed text states SIL OFL 1.1, Copyright 2014–2021 Adobe, reserved font name
  “Source”. It permits bundling/embedding/redistribution with the copyright and
  licence, forbids selling fonts alone, and constrains reserved names for
  modifications. A bundled derivative would need its own exact hash, retained
  licence and publication review; this record does not approve one.
- Compatibility: the original TrueType font round-trips Chinese PDF text through
  ReportLab 4.4.4 and pypdf 6.1.1 on Android PRoot and iOS iSH simulators.
  fpdf2 2.8.4 incorrectly drops `fvar` while leaving `avar`; this variable font
  fails its subset path. Static instantiation is diagnostic only, not shipped.

At that earlier measurement no CJK font was guaranteed in production. New baked
images now include the approved subset below; older installed rootfs images
still require availability checks.

## Approved mobile document font subset (2026-11-04)

Approval evidence: **仓库所有者（用户），会话内口头批准** on 2026-11-04
explicitly authorized the renamed common-character Noto Sans SC subset to be
baked into both mobile rootfs images by default. No personal name or ticket was
provided. This approval covers **only the exact derivative below**, not a new
weight, character set, font revision or unrelated asset. Those require renewed
owner approval. This records permission; it does not initiate a push/release or
establish App Store policy compliance.

- Source/version and source SHA-256: the 2.004-H2 variable TrueType at Google
  Fonts commit `2fe1e8c6b137fb13041a7cfca6fdcd8a910ea4dc` recorded above,
  SHA-256 `a3041811a78c361b1de50f953c805e0244951c21c5bd412f7232ef0d899af0da`.
- Derivative: **Nova Document Sans SC Regular**, PostScript name
  `NovaDocumentSansSC-Regular`, static `wght=400`; 2,357,940 bytes (original
  17,772,300 bytes). No 700 weight is bundled. Generated with fontTools 4.68.0,
  locked in `clients/flutter/tool/linux/documents/locks/wheels.json`.
- Approved derivative SHA-256:
  `88f7c79e5b9b132c8b455ad2ff8e943d36b5f65aef653c6327e604646f0617e9`.
- Character input: all valid GB2312 characters, ASCII U+0020–007E, U+00A0–024F,
  U+2000–206F, U+3000–303F, U+FF00–FFEF; sorted unique codepoints, UTF-8 with
  trailing newline in `clients/flutter/tool/linux/documents/font-charset.txt`.
  SHA-256 `9bc10dc9de455e72e726e756d8923f6f470d2e39bc3691e17e8c588f860de4b7`.
  This is a common-character subset, not full CJK coverage; missing glyphs must
  not be represented as successfully rendered text.
- Licence/copyright: SIL OFL 1.1, Copyright 2014–2021 Adobe, reserved name
  “Source”. Renamed derivative does not use “Source” in family/full/PostScript
  names; original copyright and licence name records are retained. The exact
  upstream OFL text SHA-256 remains
  `1c05c68c34f9708415aada51f17e1b0092d2cea709bf4a94cd38114f9e73d7d9`.
  Retain that text/copyright alongside the font and in the app licence list;
  do not sell the font alone. Font binaries remain generated build outputs,
  not checked-in media.
- Review evidence: static instantiation + subset + name-table rewrite in
  `prepare_font.py`; both digest-pinned ARM64 Alpine containers generated the
  same derivative hash and ReportLab 4.4.4 → pypdf 6.1.1 read back
  `中文汇总：总和 1001000` offline. This is compatibility/licence evidence in
  addition to, not a replacement for, the owner approval above.
- Installed path: `/usr/share/fonts/nova/NovaDocumentSansSC-Regular.ttf`;
  licence alongside it and `/usr/share/licenses/nova-document-font/OFL.txt`.

The ReportLab default-font `sitecustomize` hook is code, not a new font asset;
the approved font bytes, character subset, weight and SHA-256 above are unchanged.

## Approved Eclipse mobile launcher icon (2026-11-06)

The project owner supplied and reviewed the silver-white Eclipse artwork and authorized its inclusion in the public `v1.0.0dev` source. Android uses the same bytes as the iOS default appearance. This approval covers the exact launcher assets below.

| File | SHA-256 |
| --- | --- |
| `clients/flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset/AppIcon.png` | `eb8c6a9d101491d0729f2d8e1de6895e8ed172302e8aaaf05cd2687fc8def152` |
| `clients/flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset/AppIcon-dark.png` | `986850bb2f3a892349fbcce6711b05c461a27d0fad30e3e911b0eccd5d4a4e97` |
| `clients/flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset/AppIcon-tinted.png` | `fd33021cb8e7ab29162b784fbff3b055463575d60db5a46ba77fb0d787d1d8d2` |
| `clients/flutter/android/app/src/main/res/mipmap-nodpi/ic_launcher.png` | `eb8c6a9d101491d0729f2d8e1de6895e8ed172302e8aaaf05cd2687fc8def152` |

## Nova Personal Agent desktop Eclipse launcher icon (2026-11-08)

The owner confirmed the desktop display name as Nova Personal Agent (NPA), the mobile display name as NovaCore (renamed NearSide on 2026-11-30; dev builds NearSideDev), and the existing approved white Eclipse logo on all three platforms. Desktop icon sizes below are mechanical resizes of the approved mobile default PNG (`eb8c6a9d101491d0729f2d8e1de6895e8ed172302e8aaaf05cd2687fc8def152`), without new character artwork. Application/storage identifiers remain unchanged.

| File | SHA-256 |
| --- | --- |
| `clients/desktop/resources/icon-source/1024x1024.png` | `eb8c6a9d101491d0729f2d8e1de6895e8ed172302e8aaaf05cd2687fc8def152` |
| `clients/desktop/resources/icon-source/128x128.png` | `a5eec4ef43bd53590b4302afb6b33eb6fe4e480ec67f58bafe87cdfcec0eefb4` |
| `clients/desktop/resources/icon-source/16x16.png` | `070260a06a4ca6bb9fc4d6434867cafcb8b6672967b1baa1b8e45efe91e76b31` |
| `clients/desktop/resources/icon-source/22x22.png` | `5e7b3f30bb651a97f56bdf48b50e4d66511ba8c0c0934ca256a78d9f8353755e` |
| `clients/desktop/resources/icon-source/24x24.png` | `efac9cdf8215f289e90a52ad0544890b87a807087878399d9500a5f36006c9b9` |
| `clients/desktop/resources/icon-source/256x256.png` | `247f378b51691c92d0c954be05ea5b9be874ecef6ffcc67d611b664c75d351b5` |
| `clients/desktop/resources/icon-source/32x32.png` | `7f7191f25c333ba99960947febf23e472ebdffed2abc7fab55033a730675fc6d` |
| `clients/desktop/resources/icon-source/44x44.png` | `9db6c945971f84b28c2def6c2de980502f9445aae3f163b60481b13a52510d96` |
| `clients/desktop/resources/icon-source/48x48.png` | `f31b4cc0dd5f94b843c998d86c1ace0e5b65d33412ae899cc39c3f576e52cb67` |
| `clients/desktop/resources/icon-source/512x512.png` | `9f193cf98e4c9381eada1e49d71f3282be8e240a1647a1539756e260adc0051d` |
| `clients/desktop/resources/icon-source/64x64.png` | `9a5da61f89f89a68a39ba7196d0a68438ea3c832ac5ee12532303a95492fcd6e` |

## Public 1.0 documentation media

The owner approved the exact media linked by the release documentation, including the film and gallery sections it links to, on 2026-11-19. Identical copies are listed alongside their source files.

| File | SHA-256 |
| --- | --- |
| `assets/gallery/stills/iphone-feed.webp` | `ad49f0e5e69287254add58ee26e104d6169c89f389bf7f988fc3ac019ddf1b91` |
| `assets/gallery/stills/iphone-morning.webp` | `dd63c33a06af139e72969e3127849c296957b6675b806bf3e7905421c04b77e0` |
| `assets/gallery/stills/pc-build-receipt.webp` | `7f1224ca92329c53812fba0471659f08fad6fec5f8f4665b405320cbc6203fc2` |
| `assets/gallery/stills/pc-computer-use.webp` | `afd07f0c7f79fd0fb5690da98311bb000f3bf48e17808538d839f5a9a6611e8e` |
| `assets/gallery/stills/pc-draft-unsent.webp` | `44afb1013c87757af6cfd3c409fb0996c18aa9c02f47344aaea4e18744213ad0` |
| `assets/gallery/stills/pc-morning-brief.webp` | `812f736d6a2235cafe25f1df9e3790317abb140152b6873f20832fb996ea1272` |
| `assets/gallery/stills/pc-proactive-invite.webp` | `cc9a85f230379a1d85d7e76207795543cee25d04ff0af254dd9688e02dfe4928` |
| `assets/gallery/stills/pc-timeline-cited.webp` | `cf149898bbb72e4408e6839879611b0510d466c681875201df913e17c968776e` |
| `assets/gallery/stills/phone-mobile-result.webp` | `232d5570f0db7019627518319b4970946a4d6ce39d4998dfd4e165bf825d65eb` |
| `assets/gallery/stills/phone-site-dark.webp` | `0da4696d031e13c5abec3ee8dc1ec618f41233e3ac686e76bd65e1fb88eb4edb` |
| `assets/gallery/stills/phone-site-file.webp` | `643b831fa33fffdeaa2a9ab343493e98e5c298836c78d5b29b6bc30399c57e7e` |
| `assets/gallery/stills/phone-site-result.webp` | `192f49e3675c11c7f5f98d7f88a881c21aadc6b618f95df3b9186c9166cf6eaa` |
| `assets/gallery/stills/phone-voice-site.webp` | `a5299cd7362a917a9a2154ca72b2b4f31da2daeaa824f8b1fd79796b32c6bfbe` |
| `website` branch `public/media/clips/ask-first.mp4` | `42921959a9e9475d5724541d5bb5c29bb6122f773731187878f2923c0c841911` |
| `website` branch `public/media/clips/ask-first.webp` | `ada51bcae9cd0f178e4b55034859d8df51d647b4f91c8e59abc06e07c1290973` |
| `website` branch `public/media/clips/computer-use.mp4` | `28b45eef8dba7d62499dd8046051acd7233bd625a9ed0990d60a913e0c44e8ef` |
| `website` branch `public/media/clips/computer-use.webp` | `a910416ceba090497ea800b1237a1174dd008ef8f8ddf263ef999c90f87d7380` |
| `website` branch `public/media/clips/handoff-iphone.mp4` | `1503d710f2b4b20aedc518cecddc6e1ad4c8aff192b1f776f2596c9eb8b1f7d0` |
| `website` branch `public/media/clips/handoff-iphone.webp` | `53cae162bed337329ce0bc7bb5f29fbaf5455e7009018d496620609a19646b6f` |
| `website` branch `public/media/clips/handoff-mac.mp4` | `eb657bce266f656d334f971cfacec3163094f97a64ec875b2857127dfa696918` |
| `website` branch `public/media/clips/handoff-mac.webp` | `d06fb8733d52fb4309277ee88cfbd8fc75270c63a34ddc7bb1ecb4d133fbf9f2` |
| `website` branch `public/media/clips/mobile-use.mp4` | `09f8f2330589cbc9f26fd02be441daa0d6522e4c468c9efc149a60581a7aaf3b` |
| `website` branch `public/media/clips/mobile-use.webp` | `2345e590b4afbaa62237b9f1b23ae018531d181dda0cf88bccc314bb65ec0d35` |
| `website` branch `public/media/clips/morning-brief.mp4` | `6d610f10011d00e681f1a4099e73d4896fdbd0d7c7e19f29b01f0685107222c3` |
| `website` branch `public/media/clips/morning-brief.webp` | `7ab05c0d7eb9f4925bcb949d78499f1ee3441c8528253e8290f6086f26300084` |
| `website` branch `public/media/clips/phone-docx.mp4` | `da7b32057a68bd96c0a6ba5d9a4bffcdcb9d7027ba518b2a7d366ad7bd55720d` |
| `website` branch `public/media/clips/phone-docx.webp` | `fefc26588ea84573e732dac0ca552ac342626b3cbbede4bb6498b94a974c451d` |
| `website` branch `public/media/clips/phone-site.mp4` | `303113355d9aaa82b53fc7ff997c5972d9b2233e181bf6b8df4e18a7df0838ba` |
| `website` branch `public/media/clips/phone-site.webp` | `9258db9fa56937d82b0bcee9a5d4807ee548b7f78dde3a11c074be50eb5d7584` |
| `website` branch `public/media/clips/proactive-draft.mp4` | `3dbc63d9421c6aee425d50b33c1c83b597dcf001deb2ace862086895c18916ff` |
| `website` branch `public/media/clips/proactive-draft.webp` | `aa8fac099a7a207edefc9c81224dccfe16fdb5e7c6ee47cd148768af4dd4c93f` |
| `website` branch `public/media/film/nova-launch-720p.mp4` | `3e225c67494f91cafbaf884487eaad6c0148a334737e321444045975b860c8e1` |
| `website` branch `public/media/film/nova-launch-720p.webp` | `f667dc93f6a772801c4be4f73b460f9ad117cea70d687dbb6dea6c1a9d281791` |
| `website` branch `public/media/gallery/iphone-feed.webp` | `ad49f0e5e69287254add58ee26e104d6169c89f389bf7f988fc3ac019ddf1b91` |
| `website` branch `public/media/gallery/iphone-morning.webp` | `dd63c33a06af139e72969e3127849c296957b6675b806bf3e7905421c04b77e0` |
| `website` branch `public/media/gallery/pc-build-receipt.webp` | `7f1224ca92329c53812fba0471659f08fad6fec5f8f4665b405320cbc6203fc2` |
| `website` branch `public/media/gallery/pc-computer-use.webp` | `afd07f0c7f79fd0fb5690da98311bb000f3bf48e17808538d839f5a9a6611e8e` |
| `website` branch `public/media/gallery/pc-draft-unsent.webp` | `44afb1013c87757af6cfd3c409fb0996c18aa9c02f47344aaea4e18744213ad0` |
| `website` branch `public/media/gallery/pc-morning-brief.webp` | `812f736d6a2235cafe25f1df9e3790317abb140152b6873f20832fb996ea1272` |
| `website` branch `public/media/gallery/pc-proactive-invite.webp` | `cc9a85f230379a1d85d7e76207795543cee25d04ff0af254dd9688e02dfe4928` |
| `website` branch `public/media/gallery/pc-timeline-cited.webp` | `cf149898bbb72e4408e6839879611b0510d466c681875201df913e17c968776e` |
| `website` branch `public/media/gallery/phone-mobile-result.webp` | `232d5570f0db7019627518319b4970946a4d6ce39d4998dfd4e165bf825d65eb` |
| `website` branch `public/media/gallery/phone-site-dark.webp` | `0da4696d031e13c5abec3ee8dc1ec618f41233e3ac686e76bd65e1fb88eb4edb` |
| `website` branch `public/media/gallery/phone-site-file.webp` | `643b831fa33fffdeaa2a9ab343493e98e5c298836c78d5b29b6bc30399c57e7e` |
| `website` branch `public/media/gallery/phone-site-result.webp` | `192f49e3675c11c7f5f98d7f88a881c21aadc6b618f95df3b9186c9166cf6eaa` |
| `website` branch `public/media/gallery/phone-voice-site.webp` | `a5299cd7362a917a9a2154ca72b2b4f31da2daeaa824f8b1fd79796b32c6bfbe` |

## Website homepage media (2026-11-19)

On 2026-11-19 the project owner approved the v4 launch film (which shows the Nova beaver avatar) for the public website. The beaver avatar on the homepage is a byte-identical copy of the `nova_orb_avatar.png` approved on 2026-10-19, so that approval covers it without a new derivative. The poster is a single frame of the approved film (the title card at 13.2 s, no character media), and the voice clip is cut from the film's own evening track (`films/product-v4/public/voice/v_r05.wav`, 2.91–15.51 s) with the same voices the film carries.

| File | SHA-256 |
| --- | --- |
| `website` branch `public/brand/beaver.png` (identical copy of `nova_orb_avatar.png`) | `77fce72aae44c5da545f146c5a1162a05ccf13ed606f0c248e417400354fd1cf` |
| `website` branch `public/media/film/nova-launch-720p.mp4` (v4 launch film, 720p) | `933de2dfb08f5868ba677419b0bb09260b5bea14aa1c0b59bcf173b64cf88d67` |
| `website` branch `public/media/film/nova-launch-720p.webp` (poster frame) | `69abad842279e419131cdf02bfb326fda41ade2b4b78987b319ff921586f0a71` |
| `website` branch `public/media/voice/interrupt.zh.mp3` (evening interruption, 12.6 s) | `3778adb4e3cba312711efa2eaa244c298a94747c3f9501dd50148b14af6f4577` |

## Website feature media (2026-11-19)

On 2026-11-19 the project owner approved these recordings for the public website's feature sections: the R01 Timeline and Profile stills, the R02 and R03 desktop recordings (Timeline → discuss, Timeline → Build), and the three edited phone clips from `nova-v1-launch-work/films/phone-clips/out/`. All use the persona test account. The R03 completion receipt shows the recording machine's local file path; the owner reviewed it and chose not to blur it. No pairing QR codes, fingerprints, AI-generated user avatars or unblurred R04 footage are included.

| File | Source | SHA-256 |
| --- | --- | --- |
| `website` branch `public/media/clips/timeline-discuss.mp4` | R02 `video/02-chat.mp4`, 1600 wide, no audio | `66f30e4b01a55bd4cfb9b61ee70dc38b6a538d35ff64b5d53300dc24d65f3088` |
| `website` branch `public/media/clips/timeline-discuss.webp` | poster frame | `8846dfacd768b7b13f9fcabef64d2ec7e606cac5de85f34e6e0c5709fab47022` |
| `website` branch `public/media/clips/timeline-build.mp4` | R03 `video/03-build.mp4`, 3× speed, no audio | `ec9d9b94c6aac39b72de578421db2e80e5b47682f1f162e24d0a4340f1df9f4e` |
| `website` branch `public/media/clips/timeline-build.webp` | poster frame | `5bf6bd722c9776ffdb9ccfeaf6671c0f83ddc8385564096cdfb359a4d4f1ea80` |
| `website` branch `public/media/clips/phone-paper.mp4` | `Nova-手机-论文.mp4`, 540×960 | `63ab132e069a7644aaf5d41df037d1cae0ab79b97325752a33b21abfe5bb75e2` |
| `website` branch `public/media/clips/phone-paper.webp` | poster frame | `c2e96e835388d2d032195e9cbf19c93840a6cf40299ba21680e22926702601c8` |
| `website` branch `public/media/clips/phone-lunch.mp4` | `Nova-手机-外卖.mp4`, 540×960 | `4ae857f7ec83d70634bc3105560f65a97720225de8ae854abdb7a499cf16ea46` |
| `website` branch `public/media/clips/phone-lunch.webp` | poster frame | `44adb69cb8b7aceffd608349e273000da9ecc2573713da2141e96ed84ee5da00` |
| `website` branch `public/media/clips/phone-site-v2.mp4` | `Nova-手机-个人网站.v2.mp4`, 540×960 | `fa16fde4d3df8317f5a11e05dc5e1ddfe9943515db82c8fd6464db19f1772800` |
| `website` branch `public/media/clips/phone-site-v2.webp` | poster frame | `be662c3768272aa7aadef9a34ae4ee9e2efc3d295d27fdf87d519c841853dddf` |
| `website` branch `public/media/gallery/pc-timeline.webp` | R01 `desktop/stills/lin-timeline-top` | `b4bf4422b1d62e0b7c20bbf6bed7169e672ac4219cb3bf07812a94800a97893c` |
| `website` branch `public/media/gallery/pc-profile.webp` | R01 `desktop/stills/lin-profile-top` | `b6fdb97d2a9102efae9af93216049307220fe9c7980417df5bc6b750efc421e7` |

## Website brand and edited stills (2026-11-20)

On 2026-11-20 the project owner approved these files for the public website and repository: the two phone stills the 1.0.0 release had held back (phone-docx, phone-dual-brain), the back-to-top beaver cutout (a matte of the approved `nova_orb_avatar.png`), the Eclipse app icon used as the site favicon, the Deepnovacore company logos cropped from the 2560 px masked masters, and the website copies of the approved gallery stills whose opaque surround was made transparent.

| File | SHA-256 |
| --- | --- |
| `assets/gallery/stills/phone-docx.webp` | `47a3c751f6a3e73ea7a238c366f8fcd26768def050676ede47d5c24d80bbff2b` |
| `assets/gallery/stills/phone-dual-brain.webp` | `883410ce2495810f7817c08ff9b5923581cb718504affaa37051bebf5c95550c` |
| `website` branch `public/brand/beaver-cut.png` | `98398cbb89e1513dfaa96b1e5b247c93ca780585853bad4d75ffcde18a49ac62` |
| `website` branch `public/brand/nova-icon.png` | `8a67f7cc87a4c70e0cd30ceecad71cb6e9b132add9a722d34257292355aa42fa` |
| `website` branch `public/brand/deepnovacore-logo-en-on-dark.png` | `4e31042d410979845ba218142d0533d2ea94f3edc178fd4cf7fb35d53569b2aa` |
| `website` branch `public/brand/deepnovacore-logo-en-on-light.png` | `25dfd53cb2a2e5bf272cc966d80be75f17f43ea92778ad51cdca50e8566d2cc2` |
| `website` branch `public/brand/deepnovacore-logo-zh-on-dark.png` | `edd5c34c38d81e522f5394ee7413c8a0f3226995dd08d6b29b50dbb568ac9916` |
| `website` branch `public/brand/deepnovacore-logo-zh-on-light.png` | `fc4002311d20beefa69ae9e42129c3b795be3339a3a0af11202b0a91e8e00905` |
| `website` branch `public/brand/deepnovacore-mark-hd.png` | `e8a8e2c3ad8749ae2bd70d9093f2a1eaed301752ca8a309489d3f99e8bd2122d` |
| `website` branch `public/media/gallery/iphone-feed.webp` | `98c5cce5b45786eb571c82c0e4925ecc5b961378b9ec1a59a5beacb6de2c30cf` |
| `website` branch `public/media/gallery/iphone-morning.webp` | `7e136e7aef839de10bceab83eab8e684a86288dc02640271220918b21ae5683f` |
| `website` branch `public/media/gallery/phone-docx.webp` | `306c46d1c4a1725b5d2c3129baf886381656d93edb8a3803ce28547c78d36d1d` |
| `website` branch `public/media/gallery/phone-dual-brain.webp` | `c4a822f15e03e128458905b95df695d82967ea397c8217a32d0e28329c797f9d` |
| `website` branch `public/media/gallery/phone-mobile-result.webp` | `dc2b53d0f5c1ab0429f71d8a7dbd1fdc0004e951945a2239a9313c0c66510f79` |
| `website` branch `public/media/gallery/phone-site-dark.webp` | `5a257780624d9640d2bb2975fe528a2fb668e42dc853fcc5924b6f63f0af7aa6` |
| `website` branch `public/media/gallery/phone-site-file.webp` | `15783bf687e6bdaf934b25cdd747c6346b2f21bde56ba9d43f64baadfb4bbd24` |
| `website` branch `public/media/gallery/phone-site-result.webp` | `3d7eaebd77b5460f80a441d46e6fd096455e4edcf416b37efbee8606daeb744f` |
| `website` branch `public/media/gallery/phone-voice-site.webp` | `123fac705fdf0c3ff5cd8255b3d56722222ae1773300740157652c21ee799b24` |

## Desktop tray icons (2026-11-23)

On 2026-11-23 the project owner reviewed and approved the desktop tray icons introduced in commit `bc7b2ee1` for the public repository and the v1.0.2 release. They replace the earlier crescent tray icon with the Eclipse ring on a dark square, derived from the approved Eclipse app icon. The approval covers these exact files; new sizes or edits need separate review. Later the same day the owner asked for two edits, recorded in the hashes below: the README teasers drop the "NearSide 1.1" label and the Chinese headline reads 完全本地闭环, and the header slogans read "Always on nearside" and "Never beyond nearside" with "Always on" in blue and "Never beyond" in the lighthouse orange, all set in Figtree like the 1.1.0 header.

| File | SHA-256 |
| --- | --- |
| `clients/desktop/resources/tray/tray-16.png` | `070260a06a4ca6bb9fc4d6434867cafcb8b6672967b1baa1b8e45efe91e76b31` |
| `clients/desktop/resources/tray/tray-16@2x.png` | `7f7191f25c333ba99960947febf23e472ebdffed2abc7fab55033a730675fc6d` |
| `clients/desktop/resources/tray/tray-22.png` | `5e7b3f30bb651a97f56bdf48b50e4d66511ba8c0c0934ca256a78d9f8353755e` |
| `clients/desktop/resources/tray/tray-22@2x.png` | `9db6c945971f84b28c2def6c2de980502f9445aae3f163b60481b13a52510d96` |
| `clients/desktop/resources/tray/tray-32.png` | `7f7191f25c333ba99960947febf23e472ebdffed2abc7fab55033a730675fc6d` |
| `clients/desktop/resources/tray/tray-32@2x.png` | `9a5da61f89f89a68a39ba7196d0a68438ea3c832ac5ee12532303a95492fcd6e` |

## macOS menu-bar template icons (2026-12-09)

On 2026-12-09 the project owner reviewed a local design board and approved option A ("Eclipse") as the macOS menu-bar icon for the public repository. It reduces the approved Eclipse ring to a single-colour outline with a heavier lower-right crescent, contains no character artwork, and is drawn black with alpha so `setTemplateImage(true)` lets macOS tint it for light and dark menu bars. The unread variant opens the ring at the top right around a dot. The PNGs are rasterised from the committed SVGs with `rsvg-convert` at 18 px and 36 px. Windows and Linux keep the colour tray icons above. The approval covers these exact files; new sizes or edits need separate review.

| File | SHA-256 |
| --- | --- |
| `clients/desktop/resources/tray-source/trayTemplate.svg` | `7119d286249cfd9fcf8bd774d8cab926ddba1773d0fec8ee5991aa868abb2a78` |
| `clients/desktop/resources/tray-source/trayUnreadTemplate.svg` | `4fd9da8563b7ddbfc4c48c7db97a98ec6f74db2f5515ebc12ef71783cc514d3b` |
| `clients/desktop/resources/tray/trayTemplate.png` | `c4225bac39eb5c4d140a4a8895f382817d54e831364f8721f85b806133b381a5` |
| `clients/desktop/resources/tray/trayTemplate@2x.png` | `1ddc7acbe85cfd6e62ce50fcd4a438f61553bd022380da6989091d41b050dd2c` |
| `clients/desktop/resources/tray/trayUnreadTemplate.png` | `ee50cdaee56d5511ec61729bec44f8fc8ed5cb557a07b2c799f446c84a8182e6` |
| `clients/desktop/resources/tray/trayUnreadTemplate@2x.png` | `00575ca848b7d4b9ad0a07c57cc750800009ae5b6c031799fe8620e2383d288e` |

## Lighthouse app icon, tray and menu-bar icons (2026-12-15)

On 2026-12-15 the project owner reviewed local design boards and approved the lighthouse icon (a soft sky, one warm beam, the Nova star and a mid-blue sea) for the public repository and the v1.2.0 release. It replaces the Eclipse app icon, launcher icons, tray icons and macOS menu-bar template recorded above, and contains no character artwork. The masters are `assets/brand/app-icon/*.svg`; `assets/brand/app-icon/app-icon.mjs` and `clients/desktop/scripts/make-icons.mjs` derive the rasters. The approval covers these exact files; new sizes or edits need separate review.

| File | SHA-256 |
| --- | --- |
| `assets/brand/app-icon/app-icon.mjs` | `ac0bb79f96ca38a18fe94157a6d4d9859adc0ab37d86aac86d089e50ea672903` |
| `assets/brand/app-icon/icon-blue.svg` | `f888f0819cd1a3dfc6adaed7dd285183dece7a346a30ea3bdfc0c678dec66d92` |
| `assets/brand/app-icon/icon-dark.svg` | `89b4269e6b87dc6d6376fc71499b76510e8a86119b651d04752913c61ee98987` |
| `assets/brand/app-icon/icon-light.svg` | `66c83d087f4e86401aee75828dfd41e031aec654a4b5090ebf5a71d3ddd9fa1b` |
| `assets/brand/app-icon/icon-macos.svg` | `42fe148f14fce3aa1a846e02052d27fe6bd4e1947cb328401f9cc3d034a918f4` |
| `assets/brand/npa-header.svg` | `e4430b9c9eabb9ae08e17fbc90c566b200012ead490b370a4bf3ec569e5a3966` |
| `assets/brand/teaser-en.webp` | `eac0ec3cf1b07342d01c7a11fc3734dea116836fa9c2d1d1f3e9b7da9623fd37` |
| `assets/brand/teaser-zh.webp` | `986f40de05bd93cd5ab26255bae1fb0af6ccbce908515f6ef64a8f5b5e6c2ba0` |
| `clients/desktop/resources/icon-source/1024x1024.png` | `91cbfff8eff6d6a9f9e475c4a4da2400b54a5d644e55ab6835052ca9efacf494` |
| `clients/desktop/resources/icon-source/128x128.png` | `86abad4716f9f15679ffbe75f34082daf9569449cc6503f53f6b50927a7fab4d` |
| `clients/desktop/resources/icon-source/16x16.png` | `a0178cc61d2e8701f7e0e30328d28a117c9679621528ee3d568fc7dd430aee2f` |
| `clients/desktop/resources/icon-source/22x22.png` | `24900a0115493f7030c2f6abdc3c530741d919da79c6f978b57d709c21abce77` |
| `clients/desktop/resources/icon-source/24x24.png` | `00ead0379369754807e841c79a6b666d213948efdcdb01b399995b8bce9dc633` |
| `clients/desktop/resources/icon-source/256x256.png` | `c6b5cdf5e500c47d88e619fcac3f78c928a21eb7e51c4c1d1f30e01a1ad73f8a` |
| `clients/desktop/resources/icon-source/32x32.png` | `2a60f44dbea7d8f2707135e2ecaf0aedd9a36fc067140b97d6a6c5b1b3a466d4` |
| `clients/desktop/resources/icon-source/44x44.png` | `fba52b7b84e6d1aad95ac476230667121e61fea47bc934153343eabb08a32b40` |
| `clients/desktop/resources/icon-source/48x48.png` | `fd88a9ed8a230e058f6c277ee990478ae20203695f006588e38d5e2f88a85f6c` |
| `clients/desktop/resources/icon-source/512x512.png` | `ccd994cd4b5198da342af3dbf3b819f7358aa95f3e85e239103671926e2d997c` |
| `clients/desktop/resources/icon-source/64x64.png` | `e0dbbb0cd60a6131052fd2623231bbb5c238f74987ddf0ec0be43b37f018186a` |
| `clients/desktop/resources/tray-source/16x16.png` | `26fea15f2142243172247def7193ecf8eddb5035244cddf87f9562a4f33bba87` |
| `clients/desktop/resources/tray-source/22x22.png` | `e73dade8622200bf206c33d5137fdd919a1832c12f52e92dde8dfaec6c6b40bf` |
| `clients/desktop/resources/tray-source/32x32.png` | `6a67bcd5340594bec619adb99e60f9d023fb8dd09dffbd08e5d2563473dabc9f` |
| `clients/desktop/resources/tray-source/44x44.png` | `f287fa8022fd1a4ed17c9f125042103a9c51073781b8d60c4d62023270b157bc` |
| `clients/desktop/resources/tray-source/64x64.png` | `f15a845f11ed3063a17c2b3b80eb17ee92742c6b1204880bf05777a63884fef8` |
| `clients/desktop/resources/tray-source/trayTemplate.svg` | `0235dd20a7bdda06abcbe6763f939ee7a4a4cfbd4138447e79d81f42ba5ebe37` |
| `clients/desktop/resources/tray-source/trayUnreadTemplate.svg` | `73ae4ddde120e41730b428e1f5871520eda0fc7a6ddf24bc3059a86390719fc1` |
| `clients/desktop/resources/tray/tray-16.png` | `26fea15f2142243172247def7193ecf8eddb5035244cddf87f9562a4f33bba87` |
| `clients/desktop/resources/tray/tray-16@2x.png` | `6a67bcd5340594bec619adb99e60f9d023fb8dd09dffbd08e5d2563473dabc9f` |
| `clients/desktop/resources/tray/tray-22.png` | `e73dade8622200bf206c33d5137fdd919a1832c12f52e92dde8dfaec6c6b40bf` |
| `clients/desktop/resources/tray/tray-22@2x.png` | `f287fa8022fd1a4ed17c9f125042103a9c51073781b8d60c4d62023270b157bc` |
| `clients/desktop/resources/tray/tray-32.png` | `6a67bcd5340594bec619adb99e60f9d023fb8dd09dffbd08e5d2563473dabc9f` |
| `clients/desktop/resources/tray/tray-32@2x.png` | `f15a845f11ed3063a17c2b3b80eb17ee92742c6b1204880bf05777a63884fef8` |
| `clients/desktop/resources/tray/trayTemplate.png` | `ca8ec77d23f9df08da1620c573bb5733a02fcd7022228a94de0629596df7b42c` |
| `clients/desktop/resources/tray/trayTemplate@2x.png` | `1c1b41d25061b00d9c84e48819e516a3d461ab0f9c89157d72ce02bbfbb09655` |
| `clients/desktop/resources/tray/trayUnreadTemplate.png` | `ef5b0767900e2d3dd8beba22422803418b2f5022e3446f98acaf59da5050a91d` |
| `clients/desktop/resources/tray/trayUnreadTemplate@2x.png` | `03a8607b8b7d65a1751fc00b5d59a785d0aa544600d05bb630bdb6244bbd8fc1` |
| `clients/flutter/android/app/src/main/res/mipmap-nodpi/ic_launcher.png` | `4ca9d4a601253ee87c4211c31a5a79868bd851354ca2a0e4e7896e46fb54e07b` |
| `clients/flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset/AppIcon-dark.png` | `80171d1b03d7374c46363b7fff782cd66d1f71e36a1e96c2ce96ce5536ff8491` |
| `clients/flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset/AppIcon-tinted.png` | `2c0a881d62b7910d8f8280360f4d80e358c3ebeecf4cc31802bbbc701db018ae` |
| `clients/flutter/ios/Runner/Assets.xcassets/AppIcon.appiconset/AppIcon.png` | `4ca9d4a601253ee87c4211c31a5a79868bd851354ca2a0e4e7896e46fb54e07b` |

## Mobile call Star Beast clips (2026-11-23)

On 2026-11-23 the project owner approved two animations of the already approved default Star Beast from the launch-film work, an idle loop and the chest star lighting up, as call-screen animations in the public mobile app. The files below are derived by `scripts/derive-pet-clips.py` (every second frame of the 480×480, 30 fps transparent PNG sequences, resized to 360×360, light green despill on soft edges, animated WebP at 15 fps). The app never adds motion to a user's own avatar; a portrait the user supplies that is already an animated WebP or GIF (picked from their library or imported in a persona file) plays as it is, only on that device, and is never bundled, uploaded or synced. The approval covers these exact bytes; re-encoded, retimed or new clips need separate review.

| File | Source | SHA-256 |
| --- | --- | --- |
| `clients/flutter/assets/pets/anim/connecting.webp` | idle sequence, 61 frames | `e1d1179c4e261307c9b956c306e05bc4dc57ca43d3eb7b7551c15604b8c16211` |
| `clients/flutter/assets/pets/anim/connected.webp` | chest-star sequence, 61 frames | `0c1a6bffb4a88e107196a6c546f9bea8ab7c25c6f32292217ec6f20080f131fb` |

## Desktop startup Star Beast clips (2026-11-23)

On 2026-11-23 the project owner asked for the default Star Beast call animation to play on the desktop startup screen: the idle sequence while the workbench starts, then the chest-star sequence as it opens. Both desktop files are byte-identical to the mobile call animation approved on 2026-11-23 (animated WebP, 360×360, 61 frames at 15 fps); no new derivative was made. Only the default avatar is animated, and reduced motion keeps the still portrait. Re-encoded, retimed or new clips need separate review.

| File | Sequence | SHA-256 |
| --- | --- | --- |
| `clients/desktop/src/renderer/assets/pets/connecting.webp` | Idle sequence | `e1d1179c4e261307c9b956c306e05bc4dc57ca43d3eb7b7551c15604b8c16211` |
| `clients/desktop/src/renderer/assets/pets/connected.webp` | Chest-star sequence | `0c1a6bffb4a88e107196a6c546f9bea8ab7c25c6f32292217ec6f20080f131fb` |

## Persona templates (2026-11-26)

The persona feature (name, speaking style and portrait the user chooses for the assistant) is generic code and is public. Its template catalogue in public source contains the characters approved on 2026-11-27 (below). Each further template is a character asset under this policy: its name, style text, portrait and any example lines are confidential until the owner approves the exact files and text, and an approval is recorded here with the hashes before it is merged. A style that borrows a historical figure's way of speaking is still a template under review, and its portrait must be stylized rather than a likeness. Personas users write or import stay in their own Space and devices; they are never bundled, and imported `.nova-persona` files are data that only shape tone.

## Redrawn Nova and persona templates (2026-11-27, Nova replaced 2026-11-28)

On 2026-11-27 the project owner reviewed the generated candidates and approved them for public `v1.0.0dev` source: the three new persona templates 芽芽 (`sprig`), 棉棉 (`mallow`) and 啾啾 (`pip`), and a new animated Nova that replaces the default avatar everywhere in the mobile app, including the call screen and the iOS and Android native call views. The soft-vinyl Nova first approved that day was rejected on 2026-11-28 and replaced by version v5-1: a faithful high-resolution redraw of the approved original Nova (the 128 px `nova.png`, SHA-256 `77fce72a…`) with softer eye highlights, reframed so the whole character stays inside the circular avatar. The owner approved v5-1 on 2026-11-28; the soft-vinyl Nova is no longer in source. The names and the style texts in `clients/flutter/lib/persona/persona.dart` are part of this approval, including the English names Sprig, Mallow and Pip shown in the English interface (approved the same day). 芽芽, 棉棉 and 啾啾 are original characters; the owner's reference pictures only set their soft-vinyl and pixel-art styles.

Reference portraits were made with Codex's built-in image generation (1024 px); each idle loop was made with MiniMax H3 (`fl2va`, the chosen portrait as both first and last frame, 480p, 4 s, seed 20261127), then centre-cropped, cut to 14 fps at 320×320 and saved as a looping WebP (quality 70, no audio). The Nova still is the loop's first frame at 512×512; Nova's loop uses H3 task seed 20261127 like the others. Prompts and intermediate files stay outside the repository.

| File | Character | SHA-256 |
| --- | --- | --- |
| ~~`clients/flutter/assets/pets/nova.webp`~~ | Nova v5-1 idle loop, replaced on 2026-12-03 (see below) | `f50a186a89f5278a0b986bdb6ec77d7b707de3d947c1402e9c34505efecadf4f` |
| ~~`clients/flutter/assets/pets/nova.png`~~ | Nova v5-1 still, replaced on 2026-12-03 | `fe6afba579440d2539c9cb2bf364dc839980ddf7a04f1c15b3c717f405cbdec2` |
| ~~`clients/flutter/packages/nova_audio/ios/nova_audio/Sources/nova_audio/Resources/nova_orb_avatar.png`~~ (identical copy) | Nova v5-1 still, replaced on 2026-12-03 | `fe6afba579440d2539c9cb2bf364dc839980ddf7a04f1c15b3c717f405cbdec2` |
| ~~`clients/flutter/packages/nova_audio/android/src/main/res/drawable-nodpi/nova_orb_avatar.png`~~ (identical copy) | Nova v5-1 still, replaced on 2026-12-03 | `fe6afba579440d2539c9cb2bf364dc839980ddf7a04f1c15b3c717f405cbdec2` |
| ~~`clients/flutter/assets/personas/sprig.webp`~~ | 芽芽 full-body idle loop, replaced on 2026-11-28 (see below) | `cb43390bd57ecc4ff530b5d0146606816fa7a4144b528b4d5d45b521fee3265e` |
| `clients/flutter/assets/personas/mallow.webp` | 棉棉 idle loop | `4bb94b46bebad847e897c9e8c51c8868d9b383954e7494bbf3bfc9ffcddcf6da` |
| `clients/flutter/assets/personas/pip.webp` | 啾啾 idle loop | `f1161b905d8fe48cc49f2de3bfca2cee1a6bdb552b07908ac1a5d11313243799` |

The rejected soft-vinyl Nova stays in Git history (commit `0ec9efec`) only. It was approved for public source on 2026-11-27 and replaced on 2026-11-28 for its look, not withdrawn as confidential; on 2026-12-01 the owner chose to publish that history unchanged rather than rewrite it. These versions are not referenced by any current source:

| File (historical version) | Character | SHA-256 |
| --- | --- | --- |
| ~~`clients/flutter/assets/pets/nova.webp`~~ | soft-vinyl Nova idle loop | `1b7f07c12839f957ff11f7e4cc9335a39fae266b9d9195874cd1852be1e8d15b` |
| ~~`clients/flutter/assets/pets/nova.png`~~ and both ~~`nova_orb_avatar.png`~~ copies | soft-vinyl Nova still | `d668d51ff510a09986bcf50e3a38310b557fb77ef01fff04903aea679d15acd1` |

The mobile app no longer bundles the 2026-11-23 Star Beast call clips; their files stay in the repository unreferenced. The desktop client is unchanged and keeps its approved media. Re-encoded, retimed or new derivatives of these characters need separate review.

On 2026-11-28 the owner chose the Chinese name 诺诺 for Nova. The Chinese interface and Chinese prompts call the default persona 诺诺; English keeps Nova, and the product, the app and NovaCore keep the name Nova. On 2026-11-30 the owner renamed the app NearSide (dev builds NearSideDev); the persona names are unchanged. The stored default persona stays `Nova`, so the name follows the interface language.

On 2026-12-08 the desktop client started shipping the same approved files so its persona templates match mobile. They are byte-identical copies (same SHA-256, no re-encoding, resizing or new derivative) of the current mobile versions recorded in this file: the Nova idle loop and still of 2026-12-05 and the 芽芽 (head close-up, 2026-11-28), 棉棉 and 啾啾 loops. The desktop's default portrait `nova-avatar.png` now holds the mobile Nova still, so the 2026-10-19 desktop portrait (`06d05cef…`) remains in Git history only. The 2026-10-19 idle movie `nova-idle.mp4` and the 2026-11-23 Star Beast startup clips stay in the repository, but the chat companion and the startup screen now play the Nova idle loop instead.

| Desktop file | Copy of | SHA-256 |
| --- | --- | --- |
| `clients/desktop/src/renderer/assets/personas/nova.webp` | `clients/flutter/assets/pets/nova.webp` | `3739bbb9255e8d6023423ae17f71cbbc15f4745edaa3a4b762964be15f103a61` |
| `clients/desktop/src/main/nova-avatar.png` | `clients/flutter/assets/pets/nova.png` | `46c56d8662338416c4bebd2917e1e05e4e44fa7a106447d3cc97c72e09b8bb46` |
| `clients/desktop/src/renderer/assets/personas/sprig.webp` | `clients/flutter/assets/personas/sprig.webp` | `ad4a9e58ff11583c08c1d5b080e5dfb93ac5adfec11cd4b8f898ff13a9b5b5d8` |
| `clients/desktop/src/renderer/assets/personas/mallow.webp` | `clients/flutter/assets/personas/mallow.webp` | `4bb94b46bebad847e897c9e8c51c8868d9b383954e7494bbf3bfc9ffcddcf6da` |
| `clients/desktop/src/renderer/assets/personas/pip.webp` | `clients/flutter/assets/personas/pip.webp` | `f1161b905d8fe48cc49f2de3bfca2cee1a6bdb552b07908ac1a5d11313243799` |

## Persona call clips and the big-head 芽芽 (2026-11-28)

On 2026-11-28 the owner approved, for public `v1.0.0dev` source, a head close-up 芽芽 (candidate 1 of three, replacing the full-body 芽芽 idle loop of 2026-11-27, which is no longer in source) and two call-screen loops for Nova and each persona template: one played while the user speaks (listening) and one while the character speaks. The call screen plays a template's loops only while that template's own portrait is the one shown; a portrait the user picked never gets them. The owner asked to keep the files small.

The 芽芽 reference portrait was made with Codex's built-in image generation and cropped to the head. Every loop was made with MiniMax H3 (`fl2va`, the character's approved portrait as both first and last frame, 480p, 4 s, seed 20261127), then centre-cropped, cut to 14 fps at 320×320 and saved as a looping WebP (quality 64, no audio). Prompts and intermediate files stay outside the repository.

| File | Character | SHA-256 |
| --- | --- | --- |
| ~~`clients/flutter/assets/personas/calls/nova-listening.webp`~~ | Nova v5-1 listening, replaced on 2026-12-03 | `891e6f8d9dc98e854ad7cfdef78eefc18aca64cc94b3aaa95fc0dccf278366b7` |
| ~~`clients/flutter/assets/personas/calls/nova-speaking.webp`~~ | Nova v5-1 speaking (paws stay on the chest; the owner asked for no hand gesture), replaced on 2026-12-03 | `731706085db6bea08760a22ba5f07a922deff83656f501bce7665602808810a3` |
| `clients/flutter/assets/personas/sprig.webp` | 芽芽 idle loop (head close-up) | `ad4a9e58ff11583c08c1d5b080e5dfb93ac5adfec11cd4b8f898ff13a9b5b5d8` |
| `clients/flutter/assets/personas/calls/sprig-listening.webp` | 芽芽 listening | `3449bdeaa7d81a4aab1ad8a334b6aed683e12d867b46791b01e143005e30c3d7` |
| `clients/flutter/assets/personas/calls/sprig-speaking.webp` | 芽芽 speaking | `9ddf88999e46a38a9a32a5b4b18b5a327761b5ccfe261c69b54d08cb73fb347e` |
| `clients/flutter/assets/personas/calls/mallow-listening.webp` | 棉棉 listening | `9d7998864355e7ec3fac5f6140c51789583d00995e88ee1cab080dbdf31c7fec` |
| `clients/flutter/assets/personas/calls/mallow-speaking.webp` | 棉棉 speaking | `a25f8e9b97383c0645d7dbd74116c425cd90f5d59183fce6ed6ea05f7d59e529` |
| `clients/flutter/assets/personas/calls/pip-listening.webp` | 啾啾 listening | `b4317b556d179e4ada60d7b7dcfd88a2d447bc38e92d823ba87a4ac6266886ae` |
| `clients/flutter/assets/personas/calls/pip-speaking.webp` | 啾啾 speaking | `db6a39b49895cb17ab3bde6bc7a5abe006009ccb42987a1a20ef9bb59a88a744` |

Re-encoded, retimed or new derivatives need separate review.

## Matted persona listening loops (2026-11-30)

On 2026-11-30 the owner chose, from a design board, option B for the meet-your-assistant cover: each character stands in a disc of its own colour instead of on the cream square. The board showed these mattes, and the owner approved them for public `v1.0.0dev` source. They are derivatives of the 2026-11-28 listening loops above. Each frame's cream surround, and the ground shadow joined to it, was flood-filled from the frame edges and made transparent by `clients/flutter/tool/cutout_personas.py`. The figure, frame count and timing are unchanged, and the files are saved as looping WebP with alpha at quality 64. They are used only on the meet-your-assistant screen.

| File | Character | SHA-256 |
| --- | --- | --- |
| ~~`clients/flutter/assets/personas/cutout/nova-listening.webp`~~ | Nova v5-1 listening, matted, replaced on 2026-12-03 | `f17d0ed71c3dace38466d4259100e0f296d2c934c31be7c634fc4ae92bfd04bb` |
| `clients/flutter/assets/personas/cutout/sprig-listening.webp` | 芽芽 listening, matted | `1c57bc7e20ac93079441957d0b986edd7091d55fe7f01e2d1ec2a47c7e862d42` |
| `clients/flutter/assets/personas/cutout/mallow-listening.webp` | 棉棉 listening, matted | `53fa6f4678fdb72d39b13e32f1a86f66e3a0f92d2052d67f62ddb890e599f0de` |
| `clients/flutter/assets/personas/cutout/pip-listening.webp` | 啾啾 listening, matted | `3c26ff037f62032ea29dbfe5b7ba463bdd8580e00b1853abf917cc622f099b2c` |

Re-encoded, retimed or new derivatives need separate review.

## NearSide 1.1.0 README screenshots (2026-12-01)

On 2026-12-01 the owner asked for these iPhone screenshots to appear in the public README (English under `en/`, Chinese under `zh/`). They were captured on the owner's iPhone 13 Pro and re-encoded to WebP at 720 px wide, quality 80. The profile, artifacts, schedules, timeline, diary and model-settings screens, and the English meet and chat screens, come from fictional demo Spaces seeded by the dev tools. The Chinese meet and chat screens were supplied by the owner the same day from a demo Space; the chat one shows an English UI with a Chinese conversation. The browser and offline call screens were recorded live by the owner and show only public web pages and the call screen. The companion portraits shown are already approved public assets: Nova (v5-1 redraw, 2026-11-28), 芽芽, 棉棉 and 啾啾 (2026-11-27). At screenshot size they count as derivatives, and their approval covers this use only.

`poster.webp` in each folder lays out ten of these screenshots, rendered from a local HTML page. The screens sit in phone frames on a soft background, each with a translucent caption pill at the top. The offline call screen also has a round magnifier showing its own status bar (airplane mode, battery) at about 3×, cropped from the same capture. Output is 2080 × 1740, quality 82. It adds no new character art.

The browser screens show third-party websites (BOSS 直聘, Product Hunt) as the agent saw them. In the Chinese `b1-browser.webp`, the recruiters' names are blurred. Uncropped captures, discarded frames and the poster source stay outside Git.

On 2026-12-01 the Chinese `a2-chat-tools.webp` and `a5-profile.webp` were replaced with captures from a Space using the approved 芽芽 preset, taken on the build with the new chat bubbles. The Chinese poster captions 02 and 03 now read 「你的伙伴」 and 「Browser-Use」.

| File | SHA-256 |
| --- | --- |
| `assets/gallery/launch/en/a1-meet.webp` | `f3c98d89d8f761f110f3c107bdbbc0ece232916b5c6440c45aae23ab69c37422` |
| `assets/gallery/launch/en/a2-chat-tools.webp` | `378f77fb03a4f06d71bc856b240d60c132540bab9480d13442abd27773978d7a` |
| `assets/gallery/launch/en/a4-offline-call.webp` | `65efa977320e98492520b57c7a88e238fe7def9e0ca3909dbe26e4218916272f` |
| `assets/gallery/launch/en/a5-profile.webp` | `fe6b30f7c157e39a46ccd7feb396aeccb61055c55a5f70d655e457fa0886e2d1` |
| `assets/gallery/launch/en/b1-browser.webp` | `a786b63ff0889f154e715ea885367b47ec929c057e23052a021b5610f4d1088e` |
| `assets/gallery/launch/en/b3-artifacts.webp` | `08026234f9e22664b0bc58d574f8f8f976edafcaeb5b0f90514510c9fd5c01fe` |
| `assets/gallery/launch/en/b4-schedules.webp` | `f8f378fc91683767d31a13ce1d9600e42fa0e62c5482e185a6be31f0fc6c2711` |
| `assets/gallery/launch/en/b5-timeline.webp` | `a57820ae530b6d7d41c8aa30c433fd0e3ef632d65a8faf4f1e76ee4f9d791f11` |
| `assets/gallery/launch/en/b6-diary.webp` | `edea5492a3012b73163d379a9a7a542dc0fc14ca1f6f84f5150819ede213380f` |
| `assets/gallery/launch/en/poster.webp` | `fc5070f7420aaec6ff537e1360546c884a8ed216fb1d55f6980f76eabdf65868` |
| `assets/gallery/launch/en/t2-models.webp` | `c62f51305ac9da5a8da89639c915344321ea43127c98e2f29a372c4e93d01b11` |
| `assets/gallery/launch/zh/a1-meet.webp` | `eea6b01e3a715279f8b37ebf8a2a9be89b0836917847ef7dd16556a6bc5a418a` |
| `assets/gallery/launch/zh/a2-chat-tools.webp` | `978c1d296127c847ddcb45b5043ebfc084fefc562154c202791126803fae23b1` |
| `assets/gallery/launch/zh/a4-offline-call.webp` | `c8b0b7f272a9d3e6c06b063c4e5a1701c7a63c7635dcc55dc54e4b4f5e1f7a1d` |
| `assets/gallery/launch/zh/a5-profile.webp` | `83105d8f639327170c23498871b93a741ed460da567aef0afe0a67e7ea17b7ed` |
| `assets/gallery/launch/zh/b1-browser.webp` | `f50c16f5dc670eda346fbe81349d461cd738a12959ef7686b6098d375455bb9e` |
| `assets/gallery/launch/zh/b3-artifacts.webp` | `499dbb9d78863f4035821aa4a261e6336b3dbf974b333c6a2be920365bbba671` |
| `assets/gallery/launch/zh/b4-schedules.webp` | `8602efcf7014341923fd0a1ca54a46ec5e5f0454bb6d1a5542c93dda4d70e00b` |
| `assets/gallery/launch/zh/b5-timeline.webp` | `b9c4b3024d75096e69bd04dc5fce7f40a77c9964984c1b1bb9c477740123f8bb` |
| `assets/gallery/launch/zh/b6-diary.webp` | `8aaa0a5a6f0da08223989c2f9067f712a2a5c4f580581f2e662d09e1143b97be` |
| `assets/gallery/launch/zh/poster.webp` | `6f5be022d71c41e22afe960467c0dffbf48eed6e1b79a54036667f4a69e2001d` |
| `assets/gallery/launch/zh/t2-models.webp` | `2cec65791328bfd18110a7f03935c282f811ed62b2e9e31286d102f3e8f97502` |

New captures, crops or re-encodes need separate review.

## Soft-clay bear Nova (2026-12-03)

(Corrected on 2026-12-12: this entry first called the character a beaver; it is a bear, as the files show. The files and approval are unchanged.)

On 2026-12-03 the owner replaced the v5-1 Nova (2026-11-28) with a new soft-clay bear so that Nova matches the 芽芽, 棉棉 and 啾啾 templates: a round dusty slate-blue bear with a cream muzzle and belly, hugging an amber star, framed as a front-facing half-body bust that fills most of the frame. The owner felt the v5-1 Nova was too small in its frame, flat next to the other templates and on an unattractive cream ground; the new one sits on a pale cool blue ground (`#e8f0f9`) instead. The owner picked candidate C from four, asked for a bigger half-body framing without the tail and without teeth (version C1), then picked one of three idle loops and approved the listening and speaking loops, for public `v1.0.0dev` source. Nova is an original character; the 芽芽 and 棉棉 portraits only set the series style.

The portrait was made with Codex's built-in image generation (1254 px). Every loop was made with MiniMax H3 (`fl2va`, the C1 portrait at 768 px as both first and last frame, 480p, which H3 rendered as 480×480, 4 s, 50 steps, seed 20261127), then cut to 14 fps at 320×320 and saved as a looping WebP with no audio (idle quality 70, call loops quality 64). Unlike v5-1, the Nova still is the C1 portrait itself scaled to 512×512, because the loop's first frame is only 480 px; the loops start and end on that same portrait. The matted listening loop was made from the new listening loop with the `matte()` function of `clients/flutter/tool/cutout_personas.py` at Nova's tolerance; frame count and timing are unchanged. Prompts and intermediate files stay outside the repository.

| File | Character | SHA-256 |
| --- | --- | --- |
| ~~`clients/flutter/assets/pets/nova.webp`~~ | Nova star idle loop, replaced on 2026-12-05 (see below) | `7601b810ce0b0b53d5b5ec4cd7ab0e51f48467e2845fc2c6d97ccc912ef0e2b0` |
| ~~`clients/flutter/assets/pets/nova.png`~~ | Nova star still, replaced on 2026-12-05 | `731c9a18eb57d15c23a65cd0357d6e31c93dee0c95b1ffa549191191d3f7452e` |
| ~~`clients/flutter/packages/nova_audio/ios/nova_audio/Sources/nova_audio/Resources/nova_orb_avatar.png`~~ (identical copy) | Nova star still, replaced on 2026-12-05 | `731c9a18eb57d15c23a65cd0357d6e31c93dee0c95b1ffa549191191d3f7452e` |
| ~~`clients/flutter/packages/nova_audio/android/src/main/res/drawable-nodpi/nova_orb_avatar.png`~~ (identical copy) | Nova star still, replaced on 2026-12-05 | `731c9a18eb57d15c23a65cd0357d6e31c93dee0c95b1ffa549191191d3f7452e` |
| ~~`clients/flutter/assets/personas/calls/nova-listening.webp`~~ | Nova star listening, replaced on 2026-12-05 | `8694affb6dd7251cec2304a1f65ba57ec1cef0ad04fabc88eb685c3cd306d89f` |
| ~~`clients/flutter/assets/personas/calls/nova-speaking.webp`~~ | Nova star speaking (paws stay on the star; no hand gesture), replaced on 2026-12-05 | `6597a14e3b63163beb4d8ff97ac57344c90ff180dee7077d1d47a13472b8adc8` |
| ~~`clients/flutter/assets/personas/cutout/nova-listening.webp`~~ | Nova star listening, matted, replaced on 2026-12-05 | `311c7f8243db2aa4c2c092980d8bdeb92c2a7e5014f57b287672b7e9ede7651e` |

The v5-1 Nova files stay in Git history only and are not referenced by any current source. The README screenshots and posters of 2026-12-01 still show the v5-1 Nova; that approved use is unchanged until they are recaptured. The desktop client is unchanged and keeps its approved media. Re-encoded, retimed or new derivatives need separate review.

## Nova with a honey jar (2026-12-05)

On 2026-12-05 the owner, reviewing the meet-your-assistant cover, asked to swap the amber star that the soft-clay Nova hugs for something else, honey or a burger. From a board of six candidates (three honey, three burger) the owner picked H1: a round glass honey jar of amber honey with a checked cloth cover tied with string. Everything else about the 2026-12-03 Nova is unchanged: the character, face, pose, soft-clay material, framing and pale cool blue ground (`#e8f0f9`). The owner reviewed the idle, listening and speaking loops and the matted listening loop side by side with the star versions, and approved them for public `v1.0.0dev` source. The honey jar carries no text, label or brand mark.

The portrait is an edit of the 2026-12-03 C1 portrait (1254 px) made with Codex's built-in image generation, asked to replace only the hugged object. The still and loops follow the 2026-12-03 recipe exactly: MiniMax H3 (`fl2va`, the new portrait at 768 px as both first and last frame, 480×480, 4 s, 50 steps, seed 20261127), cut to 14 fps at 320×320 and saved as a looping WebP with no audio (idle quality 70, call loops quality 64); the still is the portrait scaled to 512×512; the matted listening loop is the new listening loop passed through `matte()` in `clients/flutter/tool/cutout_personas.py` at Nova's tolerance. The listening loop briefly opens the mouth in one stretch; the owner accepted it. Prompts, candidates and intermediate files stay outside the repository.

| File | Character | SHA-256 |
| --- | --- | --- |
| `clients/flutter/assets/pets/nova.webp` | Nova idle loop (breathing, one blink) | `3739bbb9255e8d6023423ae17f71cbbc15f4745edaa3a4b762964be15f103a61` |
| `clients/flutter/assets/pets/nova.png` | Nova still | `46c56d8662338416c4bebd2917e1e05e4e44fa7a106447d3cc97c72e09b8bb46` |
| `clients/flutter/packages/nova_audio/ios/nova_audio/Sources/nova_audio/Resources/nova_orb_avatar.png` (identical copy) | Nova still | `46c56d8662338416c4bebd2917e1e05e4e44fa7a106447d3cc97c72e09b8bb46` |
| `clients/flutter/packages/nova_audio/android/src/main/res/drawable-nodpi/nova_orb_avatar.png` (identical copy) | Nova still | `46c56d8662338416c4bebd2917e1e05e4e44fa7a106447d3cc97c72e09b8bb46` |
| `clients/flutter/assets/personas/calls/nova-listening.webp` | Nova listening | `1777fa2ae789791d43f9fe5546a6cbc2d0d3aa4a1096b605607bde92ea7b6a46` |
| `clients/flutter/assets/personas/calls/nova-speaking.webp` | Nova speaking (paws stay on the jar; no hand gesture) | `53e4b9427a6b70d6fbc538ca667f5ac6fd0d7f8a6317505c673684b865f63328` |
| `clients/flutter/assets/personas/cutout/nova-listening.webp` | Nova listening, matted | `7b9badea63ebbd84939fb435ef854f97ba3327b7c94efd7bf639622a10077779` |

The star versions stay in Git history only and are not referenced by any current source. The desktop client was unchanged on that date; since 2026-12-08 it ships byte-identical copies of these Nova files (see the desktop persona templates entry above). Re-encoded, retimed or new derivatives need separate review.

## Third-party service marks

Connector rows show the service's own logo so it can be recognised. These are the services' trademarks, used unmodified apart from scaling and only to identify the service; they are not Nova character media and carry no endorsement.

| File | SHA-256 | Source |
| --- | --- | --- |
| `clients/flutter/assets/connectors/feishu.png` | `d14bdd87a95f69e5e69e36a9a6a515210c890a6cbc4bc6ee5aed9acbdef1c113` | Feishu logo supplied by the project owner on 2026-11-27; trimmed, squared on white and scaled to 192 px |
| `clients/flutter/assets/connectors/github.png` | `1290519b51e21c8b0121847581d0f39a4cbd4686cb6c23fbd8d57de70c613692` | GitHub logo supplied by the project owner on 2026-11-28; grey ground lifted to white, trimmed, squared and scaled to 192 px |
| `clients/flutter/assets/connectors/notion.png` | `5176e54c76ae66d2cce126991938b2eb04cc4bc730677853d80e8055f3c5f7b0` | Notion logo supplied by the project owner on 2026-11-28; grey ground lifted to white, trimmed, squared and scaled to 192 px |
| `clients/flutter/assets/connectors/qqdocs.png` | `74cb7d7077171e1ec27521147449899ee239486bd72c33d7e40b7b7dac4c7420` | Tencent Docs (腾讯文档) app icon, requested by the project owner on 2026-12-10; the 512 px artwork of App Store app 1370780836 (seller Tencent Technology (Shenzhen) Company Limited, source SHA-256 `51e332ee1fd541af7bfb4e715ae73f0271250c165bdd8375bd75159e6a33acee`), scaled to 192 px, shown full-bleed |
| `clients/flutter/assets/connectors/didi.png` | `0effda1be387e1a07fa9521ae87d6d3ef1a71e876da65ba5528069f8c0304030` | DiDi (滴滴出行) app icon, requested by the project owner on 2026-12-10; the 512 px artwork of App Store app 554499054 (seller Didi Chuxing (Beijing) Network Platform Technology Co., Ltd, source SHA-256 `612435316d9f8de959ca03754c9c927d0b17d61891fae46c31b9e4dc2114e605`), scaled to 192 px, shown full-bleed |
| `clients/flutter/assets/connectors/amap.png` | `939ddc4aa5d6b62d8111ef98c31e5b74cc4b5dbeb3a8e1ae25078ad58bca04f6` | Amap (高德地图) app icon, requested by the project owner on 2026-12-10; the 512 px artwork of App Store app 461703208 (seller AutoNavi Information Technology Co. Ltd., source SHA-256 `073e888142b2431ea6b2b598e30f0745a1404e1e7c64c1172c014bc972d1b6f1`), scaled to 192 px, shown full-bleed |


## Model and speech provider marks (added 2026-12-06, approved 2026-12-13)

The provider setup page and the speech-only keys page show each provider's own mark beside its name. These are the providers' trademarks, used only to identify the service and carrying no endorsement.

On 2026-12-13 the project owner reviewed these 21 files and approved keeping them unchanged in public source, packages, screenshots and documentation, after being told they are third-party marks used to name each service. The approval covers these exact files (the SHA-256 values below); a new provider mark, another rendition or any edit needs separate review. One brand shares one file across its sites and plans (`lib/ui/provider_logo.dart` maps preset ids to files); a provider without a file falls back to its first letter.

Official sites were tried first, but most only serve small favicons, full-bleed touch icons or block scripted downloads, so for one consistent set every file is taken from the `light` PNG renditions of the MIT-licensed [`@lobehub/icons-static-png`](https://www.npmjs.com/package/@lobehub/icons-static-png) package, version 2.13.0 (npm tarball `https://registry.npmjs.org/@lobehub/icons-static-png/-/icons-static-png-2.13.0.tgz`, upstream [lobehub/lobe-icons](https://github.com/lobehub/lobe-icons) commit `141ca93e765a089fe445164614751e507d9b27b2`), files `package/light/<name>.png` at 640 px. The bytes first fetched from unpkg were checked to be identical to that tarball's files. Its MIT copyright and licence are kept in `LICENSES/third-party/lobe-icons-NOTICE.md`. Each was trimmed to its mark, scaled to 136 px and centred on a 192 px white square. No other edit. The licence covers the package's drawings, not the marks themselves.

| File | SHA-256 | Brand (official site) | Rendition (2.13.0) | Status |
| --- | --- | --- | --- | --- |
| `clients/flutter/assets/providers/anthropic.png` | `d22fabcdfd0554d92fc605d0b6744344ebbfff121269b57036fe60383de3f873` | [Anthropic](https://www.anthropic.com/) | `light/anthropic.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/ark.png` | `ea19a5b0322349fa9d18665c74856a9939545d38d4f2d8588526dfbfa638b28f` | [Volcengine (Ark, Volcengine Speech)](https://www.volcengine.com/) | `light/volcengine-color.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/commandcode.png` | `c2c3e8c68314fb13f7b4e1f83c512f1dcd48df48a70751d48ddc6a9a2e9592b0` | [Command Code](https://commandcode.ai/) | `light/commandcode.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/deepseek.png` | `18a967bfa315039f5a8107dc713579a4ea2e421262780c14d6fd2942608b7c42` | [DeepSeek](https://www.deepseek.com/) | `light/deepseek-color.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/elevenlabs.png` | `6c12b405f32fc5f7fdbc7f22f5d81ad769b1a44c2559d6906e374b882c86bda9` | [ElevenLabs](https://elevenlabs.io/) | `light/elevenlabs.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/gemini.png` | `6931aa59ecec7fddcba2cd2e2c837b9bbb08406c9824bbb916e43fa2b8b53034` | [Google Gemini](https://gemini.google.com/) | `light/gemini-color.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/groq.png` | `54e1bd453966b7896672d13e6697d09d41b79e4ca7d2fe26928bc3bbbaadb997` | [Groq](https://groq.com/) | `light/groq.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/hunyuan.png` | `d35a14c5ee02b8d9c2dcc5341b17c1f4ba1f2f8439b06e24dfa5edbec91c7017` | [Tencent Hunyuan](https://hunyuan.tencent.com/) | `light/hunyuan-color.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/minimax.png` | `07cc04205b19e18ec7dbd034fbf3961369519cbcc5710197b43e7cbd6a0c0ab3` | [MiniMax (both sites)](https://www.minimaxi.com/) | `light/minimax-color.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/mistral.png` | `03a15ecd29b7bf9349bd18a7356f3fc508237e283dc6805b8004a35436514438` | [Mistral AI](https://mistral.ai/) | `light/mistral-color.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/moonshot.png` | `f1bfd7b60c4f5d86d04bfbc3c3212340149ab42a53f38d937dffdd80bef7ddd0` | [Moonshot AI (both sites, Kimi Coding)](https://www.moonshot.cn/) | `light/moonshot.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/openai.png` | `0e260bdc31ed5990623ec370c5de9e05821df3ba462f7fc31b7c8c35259cd346` | [OpenAI](https://openai.com/) | `light/openai.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/opencode.png` | `31b49195ec7d2aec66add6617fe0ac7cbf4dc2aebbaf9ae695d53db12629ab37` | [OpenCode (Go)](https://opencode.ai/) | `light/opencode.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/openrouter.png` | `117729dd30951411b1f70bdda1ff71340ac98a7006eac53563ff5ce5910e3401` | [OpenRouter](https://openrouter.ai/) | `light/openrouter.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/qianfan.png` | `94106de9d69e519e01da21577088eb73d9dd5c492643da105c3454165bf4c32e` | [Baidu AI Cloud Qianfan](https://cloud.baidu.com/) | `light/baiducloud-color.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/qwen.png` | `b38e41c6dc3146ba78e32845633563f90a9e5f3e24624004c06df1e4fda542c8` | [Qwen (DashScope, Bailian Coding)](https://tongyi.aliyun.com/) | `light/qwen-color.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/siliconflow.png` | `3c4117fb0c11c9f4ae681a77a14a886747e89bd0a679b2bf67ae43bdbe11563a` | [SiliconFlow](https://www.siliconflow.cn/) | `light/siliconcloud-color.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/stepfun.png` | `ec7d96321d4a8f31d198d5319c3a63e683a699315b37c3b0987d3ebbd992f704` | [StepFun](https://www.stepfun.com/) | `light/stepfun-color.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/together.png` | `6df6147981bf6d47ff6b76dd81e8cc7ae69c86b2226f4d4bf1c6544bea9b9f60` | [Together AI](https://www.together.ai/) | `light/together-color.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/xai.png` | `846423337f797cc103eb11c4ec1ccc13039de2194699258bda3cecd32a7f5656` | [xAI](https://x.ai/) | `light/xai.png` | Approved 2026-12-13 |
| `clients/flutter/assets/providers/zhipu.png` | `cfd213304288cd0de3d52eb422f4a49dcd6c8abe59a01155918f38243039f0dc` | [Zhipu AI / Z.ai (both plans)](https://bigmodel.cn/) | `light/zhipu-color.png` | Approved 2026-12-13 |

## Apple-owned artwork (added 2026-12-02, approved 2026-12-13)

The Connectors page shows Apple's own app icons for the Maps, Calendar and Photos rows. These are Apple's artwork, not Nova's.

On 2026-12-13 the project owner reviewed these 3 files and approved keeping them unchanged in public source, packages, screenshots and documentation, after being told they are Apple's own icons extracted from the iOS Simulator and that Apple restricts the use of its app icons more tightly than the provider marks above. The approval covers these exact files; another size, rendition or edit needs separate review.

Source: the `AppIcon` 1024x1024 `UIAppearanceAny` rendition in `Assets.car` of `Maps.app`, `MobileCal.app` and `Photos.app` in the local iOS 27.2 Simulator runtime, extracted unmodified and scaled down to 256x256. No other edit.

| File | SHA-256 |
| --- | --- |
| `clients/flutter/assets/apple_icons/maps.png` | `8cc23b5172df6a42d1afe9611a4a6e7271febd0850eaf9ee7e4b5af5feb43ece` |
| `clients/flutter/assets/apple_icons/calendar.png` | `6bb1c48c5ae84f4c7c0eadee58b14be5bb9dfcf0a47a92306338218db162c368` |
| `clients/flutter/assets/apple_icons/photos.png` | `90a967fc7f8d3648c5395dac0a12185ec35ddce67453a761f8b9b677d5b17f38` |

## Default persona name: 诺诺 / Nova (2026-12-12)

On 2026-12-12 the product became NearSide, and for a few hours the default persona was called NearSide too. The owner corrected that the same day: NearSide is the product, and the default persona keeps its own name, 诺诺 in Chinese and Nova in English. The character and its files (the soft-clay bear with a honey jar of 2026-12-05) are unchanged, and the file names keep `nova`. Earlier entries keep the names in use when they were written.