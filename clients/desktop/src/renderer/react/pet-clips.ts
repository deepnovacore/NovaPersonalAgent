// Approved character media (docs/ASSET_PUBLICATION.md), byte-identical to the mobile app's files.
// This file sits in react/ on purpose: same depth from react/ and chunks/, so
// the copied assets resolve from the source tree and from either bundle location.

/** Each persona template's animated portrait: NearSide's idle loop and the 芽芽, 棉棉 and 啾啾 loops mobile ships. */
export const PERSONA_PORTRAITS:Readonly<Record<string,string>>=Object.freeze({
 nova:new URL('../assets/personas/nova.webp',import.meta.url).href,
 sprig:new URL('../assets/personas/sprig.webp',import.meta.url).href,
 mallow:new URL('../assets/personas/mallow.webp',import.meta.url).href,
 pip:new URL('../assets/personas/pip.webp',import.meta.url).href,
})
/** The default NearSide's idle loop, played while the workbench starts and wherever the default portrait idles. */
export const NOVA_LOOP=PERSONA_PORTRAITS.nova!
// The startup screen loops NearSide while the workbench starts and keeps the same loop as it opens: the redrawn NearSide has no
// separate arrival clip, and the earlier Star Beast clips (assets/pets/) show the old character.
export const CLIP_IDLE=NOVA_LOOP
export const CLIP_STAR=NOVA_LOOP
