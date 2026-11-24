import { stripLikePython } from '../text/python-text.js'

const STOCK = new Set(['seed-tts-1.0', 'seed-tts-2.0'])

/**
 * Doubao TTS voices only speak on the resource of their own generation: a 1.0 voice
 * (…_mars_bigtts / …_moon_bigtts) on seed-tts-2.0 fails, and so does a 2.0 voice
 * (…_uranus_bigtts, saturn_…) on seed-tts-1.0.
 *
 * - A stock resource is corrected to the voice's generation even when it was configured
 *   explicitly: Doubao rejects the mismatched pair, so honouring it could never work.
 * - A voice whose name matches none of these patterns keeps the configured resource; its
 *   generation is not guessed.
 * - A custom resource (cloned voices, a dedicated cluster) is left exactly as configured.
 * - A blank resource is not stock either, so the caller still reports it as missing.
 */
export function volcengineTtsResourceForVoice(resource: string, voice: string): string {
  if (!STOCK.has(stripLikePython(resource))) return resource
  const name = stripLikePython(voice)
  if (name.endsWith('_uranus_bigtts') || name.startsWith('saturn_')) return 'seed-tts-2.0'
  if (name.endsWith('_mars_bigtts') || name.endsWith('_moon_bigtts')) return 'seed-tts-1.0'
  return resource
}
