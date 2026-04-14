import { spawn } from 'child_process';
import fs from 'fs';
import os from 'os';
import path from 'path';
import type { AiProvider, TranslationResult } from '@/types';

export const PROMPT_VERSION = 'v1';
const DEFAULT_CODEX_MODEL = process.env.PAPERLENS_CODEX_MODEL?.trim() || 'gpt-5.4-mini';
const DEFAULT_REASONING_EFFORT =
  process.env.PAPERLENS_CODEX_REASONING_EFFORT?.trim() || 'low';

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

export class CodexCliProvider implements AiProvider {
  name = 'codex-cli';

  async translateSegments(
    segments: Array<{ id: string; text: string }>
  ): Promise<TranslationResult[]> {
    const input = segments.map((s) => s.text).join('\n---SEGMENT_BREAK---\n');
    const fullPrompt = TRANSLATE_PROMPT + input;
    const outputPath = path.join(
      os.tmpdir(),
      `paperlens-codex-${Date.now()}-${Math.random().toString(36).slice(2)}.txt`
    );

    try {
      await runCodex(fullPrompt, outputPath);

      const rawResponse = fs.readFileSync(outputPath, 'utf8').trim();
      const translations = rawResponse.split(/---SEGMENT_BREAK---/).map((t) => t.trim());

      return segments.map((seg, i) => ({
        segment_id: seg.id,
        translated_text: translations[i] || `[번역 실패: segment ${i}]`,
        raw_response: rawResponse,
        error_code: translations[i] ? undefined : 'MISSING_TRANSLATION',
      }));
    } catch (error) {
      const errMsg = error instanceof Error ? error.message : String(error);

      // Auth expiry detection
      if (errMsg.includes('auth') || errMsg.includes('login') || errMsg.includes('token')) {
        return segments.map((seg) => ({
          segment_id: seg.id,
          translated_text: '',
          raw_response: errMsg,
          error_code: 'AUTH_EXPIRED',
        }));
      }

      // Timeout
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
    } finally {
      fs.rmSync(outputPath, { force: true });
    }
  }
}

function runCodex(prompt: string, outputPath: string): Promise<void> {
  return new Promise((resolve, reject) => {
    const child = spawn(
      'codex',
      [
        'exec',
        '--skip-git-repo-check',
        '--ephemeral',
        '--color',
        'never',
        '-m',
        DEFAULT_CODEX_MODEL,
        '-c',
        `model_reasoning_effort="${DEFAULT_REASONING_EFFORT}"`,
        '--output-last-message',
        outputPath,
        '-',
      ],
      {
        env: { ...process.env },
        stdio: ['pipe', 'pipe', 'pipe'],
      }
    );

    let stdout = '';
    let stderr = '';

    const timeout = setTimeout(() => {
      child.kill('SIGTERM');
      reject(new Error(`codex exec timed out after 120000ms\n${stderr || stdout}`));
    }, 120_000);

    child.stdout.on('data', (chunk) => {
      stdout += chunk.toString();
    });

    child.stderr.on('data', (chunk) => {
      stderr += chunk.toString();
    });

    child.on('error', (error) => {
      clearTimeout(timeout);
      reject(error);
    });

    child.on('close', (code) => {
      clearTimeout(timeout);
      if (code === 0) {
        resolve();
        return;
      }

      reject(
        new Error(
          [stderr.trim(), stdout.trim()].filter(Boolean).join('\n') || `codex exited with code ${code}`
        )
      );
    });

    child.stdin.end(prompt);
  });
}
