declare module 'qrcode' {
  /** The subset of qrcode 1.5 the runtime uses: the module matrix of one code. */
  export function create(text: string, options?: {errorCorrectionLevel?: 'L' | 'M' | 'Q' | 'H'}): {modules: {size: number, data: Uint8Array}}
  const QRCode: {create: typeof create, toString(text: string, options?: Record<string, unknown>): Promise<string>}
  export default QRCode
}
