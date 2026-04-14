import { execFile } from 'child_process';
import { promisify } from 'util';
import type { AiProvider, TranslationResult } from '@/types';

const execFileAsync = promisify(execFile);

export const PROMPT_VERSION = 'v1';

const TRANSLATE_PROMPT = `You are an expert academic paper translator. Translate the following academic text segments from English to Korean.

Rules:
- Maintain academic tone and precision
- Keep technical terms in English with Korean explanation in parentheses when first mentioned
- Preserve mathematical notation and formulas as-is
- Keep proper nouns, model names, and dataset names in English
- Each segment is separated by "---SEGMENT_BREAK---"
- Output translations in the same order, separated by "---SEGMENT_BREAK---"
- Do NOT add any commentary or explanation, only the translations

Segments to translate:
`;

export class ClaudeCliProvider implements AiProvider {
  name = 'claude-cli';

  async translateSegments(
    segments: Array<{ id: string; text: string }>
  ): Promise<TranslationResult[]> {
    const input = segments.map((s) => s.text).join('\n---SEGMENT_BREAK---\n');
    const fullPrompt = TRANSLATE_PROMPT + input;

    try {
      const { stdout } = await execFileAsync('claude', ['--print', fullPrompt], {
        timeout: 120_000,
        maxBuffer: 10 * 1024 * 1024,
        env: { ...process.env },
      });

      const rawResponse = stdout.trim();
      const translations = rawResponse.split(/---SEGMENT_BREAK---/).map((t) => t.trim());

      return segments.map((seg, i) => ({
        segment_id: seg.id,
        translated_text: translations[i] || `[번역 실패: segment ${i}]`,
        raw_response: rawResponse,
        error_code: translations[i] ? undefined : 'MISSING_TRANSLATION',
      }));
    } catch (error) {
      const errMsg = error instanceof Error ? error.message : String(error);

      if (errMsg.includes('auth') || errMsg.includes('login') || errMsg.includes('token')) {
        return segments.map((seg) => ({
          segment_id: seg.id,
          translated_text: '',
          raw_response: errMsg,
          error_code: 'AUTH_EXPIRED',
        }));
      }

      if (errMsg.includes('ETIMEDOUT') || errMsg.includes('timed out')) {
        return segments.map((seg) => ({
          segment_id: seg.id,
          translated_text: '',
          raw_response: errMsg,
          error_code: 'TIMEOUT',
        }));
      }

      return segments.map((seg) => ({
        segment_id: seg.id,
        translated_text: '',
        raw_response: errMsg,
        error_code: 'CLI_ERROR',
      }));
    }
  }
}
