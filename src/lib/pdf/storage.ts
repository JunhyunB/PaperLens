import fs from 'fs';
import path from 'path';
import { resolveDataDir } from '@/lib/db/schema';

function getPdfStorageDir(): string {
  const dir = path.join(resolveDataDir(), 'pdfs');
  fs.mkdirSync(dir, { recursive: true });
  return dir;
}

export function getStoredPdfPath(hash: string): string {
  return path.join(getPdfStorageDir(), `${hash}.pdf`);
}

export function hasStoredPdf(hash: string): boolean {
  return fs.existsSync(getStoredPdfPath(hash));
}

export function storePdfBuffer(hash: string, buffer: Buffer): string {
  const pdfPath = getStoredPdfPath(hash);
  fs.writeFileSync(pdfPath, buffer);
  return pdfPath;
}
