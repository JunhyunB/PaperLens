import { getDocument as getPdfDocument } from 'pdfjs-dist/legacy/build/pdf.mjs';
import * as pdfjsWorker from 'pdfjs-dist/legacy/build/pdf.worker.mjs';
import type { BBox } from '@/types';
import crypto from 'crypto';

export const EXTRACTOR_VERSION = 'pdfjs-5.x-v3';

const EMAIL_PATTERN = /\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b/i;
const AFFILIATION_PATTERN =
  /\b(university|college|institute|department|school|laboratory|lab|research|google brain|google research|openai|microsoft|meta|nvidia|samsung|alibaba|huawei)\b/i;
const FOOTNOTE_PATTERN =
  /(equal contribution|work performed while|current address|corresponding author|these authors contributed|authors contributed equally)/i;
const TITLE_STOPWORDS = new Set([
  'a',
  'an',
  'and',
  'all',
  'as',
  'at',
  'by',
  'for',
  'from',
  'in',
  'into',
  'is',
  'need',
  'of',
  'on',
  'or',
  'the',
  'to',
  'with',
  'without',
  'you',
]);

// In Next/Turbopack server routes, pdf.js fake-worker dynamic imports can fail
// because the emitted worker chunk path is not stable. Expose the worker module
// directly so pdf.js uses the in-memory handler instead of importing by path.
(globalThis as typeof globalThis & { pdfjsWorker?: typeof pdfjsWorker }).pdfjsWorker = pdfjsWorker;

interface ExtractedSegment {
  page_num: number;
  type: 'paragraph' | 'heading' | 'caption' | 'formula';
  bbox: BBox;
  text: string;
  reading_order: number;
}

export interface ExtractionResult {
  segments: ExtractedSegment[];
  page_count: number;
  hash: string;
}

export async function extractSegments(pdfBuffer: Buffer): Promise<ExtractionResult> {
  const hash = crypto.createHash('sha256').update(pdfBuffer).digest('hex');
  const uint8 = new Uint8Array(pdfBuffer);
  const pdf = await getPdfDocument({
    data: uint8,
    useSystemFonts: true,
  }).promise;
  const pageCount = pdf.numPages;
  const segments: ExtractedSegment[] = [];
  let globalOrder = 0;
  let frontMatterEnded = false;

  for (let pageNum = 1; pageNum <= pageCount; pageNum++) {
    const page = await pdf.getPage(pageNum);
    const textContent = await page.getTextContent();
    const viewport = page.getViewport({ scale: 1.0 });

    // Group text items into paragraphs by proximity
    const paragraphs = groupIntoParagraphs(textContent.items as TextItem[], viewport.height);

    for (const para of paragraphs) {
      const trimmedText = para.text.trim();
      if (trimmedText.length === 0) continue;

      let segType = classifySegment(trimmedText);
      const shouldEndFrontMatter = pageNum === 1 && isFrontMatterBoundary(trimmedText);

      if (pageNum === 1 && !frontMatterEnded && isLikelyPaperTitle(trimmedText)) {
        segType = 'heading';
      }

      if (shouldSkipSegment(trimmedText, segType, pageNum, frontMatterEnded)) {
        if (shouldEndFrontMatter) {
          frontMatterEnded = true;
        }
        continue;
      }

      segments.push({
        page_num: pageNum,
        type: segType,
        bbox: para.bbox,
        text: trimmedText,
        reading_order: globalOrder++,
      });

      if (shouldEndFrontMatter) {
        frontMatterEnded = true;
      }
    }
  }

  return { segments, page_count: pageCount, hash };
}

interface TextItem {
  str: string;
  dir: string;
  transform: number[];
  width: number;
  height: number;
  hasEOL: boolean;
}

interface ParagraphAccum {
  text: string;
  bbox: BBox;
  lastY: number;
  lineHeight: number;
}

function groupIntoParagraphs(items: TextItem[], pageHeight: number): ParagraphAccum[] {
  if (items.length === 0) return [];

  const paragraphs: ParagraphAccum[] = [];
  let current: ParagraphAccum | null = null;

  for (const item of items) {
    if (!item.str && !item.hasEOL) continue;

    const x = item.transform[4];
    const y = pageHeight - item.transform[5]; // flip Y to top-down
    const w = item.width;
    const h = item.height || 12;

    if (!current) {
      current = {
        text: item.str,
        bbox: { x, y, width: w, height: h },
        lastY: y,
        lineHeight: h,
      };
      if (item.hasEOL) {
        current.text += '\n';
      }
      continue;
    }

    const yGap = Math.abs(y - current.lastY);
    const isNewParagraph = yGap > current.lineHeight * 1.8;

    if (isNewParagraph && current.text.trim().length > 0) {
      paragraphs.push(current);
      current = {
        text: item.str,
        bbox: { x, y, width: w, height: h },
        lastY: y,
        lineHeight: h,
      };
    } else {
      // Same paragraph - append
      if (yGap > current.lineHeight * 0.5) {
        // New line within paragraph
        current.text = current.text.trimEnd() + ' ' + item.str;
      } else {
        current.text += item.str;
      }

      // Expand bbox
      const minX = Math.min(current.bbox.x, x);
      const minY = Math.min(current.bbox.y, y);
      const maxX = Math.max(current.bbox.x + current.bbox.width, x + w);
      const maxY = Math.max(current.bbox.y + current.bbox.height, y + h);
      current.bbox = { x: minX, y: minY, width: maxX - minX, height: maxY - minY };
      current.lastY = y;
      if (h > 0) current.lineHeight = h;
    }

    if (item.hasEOL) {
      // EOL marker - might be paragraph break handled above
    }
  }

  if (current && current.text.trim().length > 0) {
    paragraphs.push(current);
  }

  return paragraphs;
}

function classifySegment(text: string): 'paragraph' | 'heading' | 'caption' | 'formula' {
  const trimmed = text.trim();

  // Heading heuristics: short text, often starts with number or is all uppercase
  if (trimmed.length < 100 && /^(\d+\.?\s|[A-Z][A-Z\s]+$|Abstract|Introduction|Conclusion|References|Appendix)/m.test(trimmed)) {
    return 'heading';
  }

  // Caption: starts with "Figure" or "Table"
  if (/^(Figure|Fig\.|Table|Tab\.)\s*\d/i.test(trimmed)) {
    return 'caption';
  }

  // Formula: high ratio of math symbols
  const mathChars = (trimmed.match(/[=+\-×÷∑∏∫∂√∞≈≠≤≥±∈∉⊂⊃∪∩]/g) || []).length;
  if (mathChars / trimmed.length > 0.15 && trimmed.length < 200) {
    return 'formula';
  }

  return 'paragraph';
}

function isFrontMatterBoundary(text: string): boolean {
  return /^(abstract|1\.?\s+introduction|introduction)\b/i.test(text);
}

function isLikelyAuthorLine(text: string): boolean {
  const tokens = text
    .replace(/[*†‡]/g, ' ')
    .split(/\s+/)
    .map((token) => token.replace(/[.,]/g, ''))
    .filter(Boolean);

  if (tokens.length < 2 || tokens.length > 5) {
    return false;
  }

  const normalizedTokens = tokens.map((token) => token.toLowerCase());
  if (normalizedTokens.some((token) => TITLE_STOPWORDS.has(token))) {
    return false;
  }

  return tokens.every((token) => /^[A-ZŁ][A-Za-zŁł.'-]*$/.test(token));
}

function isLikelyPaperTitle(text: string): boolean {
  const trimmed = text.trim();
  if (trimmed.length < 18 || trimmed.length > 160) {
    return false;
  }

  if (EMAIL_PATTERN.test(trimmed) || AFFILIATION_PATTERN.test(trimmed) || FOOTNOTE_PATTERN.test(trimmed)) {
    return false;
  }

  const tokens = trimmed
    .replace(/[*†‡:]/g, ' ')
    .split(/\s+/)
    .map((token) => token.replace(/[.,]/g, ''))
    .filter(Boolean);

  if (tokens.length < 4 || tokens.length > 16) {
    return false;
  }

  return tokens.every((token) => {
    const lower = token.toLowerCase();
    if (TITLE_STOPWORDS.has(lower)) {
      return true;
    }
    return /^[A-ZŁ][A-Za-zŁł-]*$/.test(token);
  });
}

function shouldSkipSegment(
  text: string,
  segType: 'paragraph' | 'heading' | 'caption' | 'formula',
  pageNum: number,
  frontMatterEnded: boolean
): boolean {
  const trimmed = text.trim();

  if (/^arxiv:/i.test(trimmed)) return true;
  if (/^\d+\s*(?:\/\s*\d+)?$/.test(trimmed) && segType !== 'heading') return true;
  if (EMAIL_PATTERN.test(trimmed)) return true;
  if (/^[*†‡]/.test(trimmed) || FOOTNOTE_PATTERN.test(trimmed)) return true;

  if (pageNum === 1 && !frontMatterEnded) {
    if (isLikelyPaperTitle(trimmed)) return false;
    if (shouldEndFrontMatter(trimmed)) return false;
    if (AFFILIATION_PATTERN.test(trimmed) && trimmed.length <= 120) return true;
    if (isLikelyAuthorLine(trimmed)) return true;
    if (trimmed.length <= 180) return true;
  }

  return false;
}

function shouldEndFrontMatter(text: string): boolean {
  return isFrontMatterBoundary(text);
}
