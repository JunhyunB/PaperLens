import { execFileSync } from 'child_process';
import type { AiProvider } from '@/types';
import { CodexCliProvider } from './codex-cli';
import { ClaudeCliProvider } from './claude-cli';

const providers: Record<string, () => AiProvider> = {
  'codex-cli': () => new CodexCliProvider(),
  'claude-cli': () => new ClaudeCliProvider(),
};

let activeProvider: AiProvider | null = null;

function hasCommand(command: string): boolean {
  try {
    execFileSync('which', [command], { stdio: 'ignore' });
    return true;
  } catch {
    return false;
  }
}

function resolveDefaultProviderName(): string {
  const explicit = process.env.PAPERLENS_PROVIDER?.trim();
  if (explicit) {
    return explicit;
  }

  if (hasCommand('codex')) {
    return 'codex-cli';
  }

  if (hasCommand('claude')) {
    return 'claude-cli';
  }

  return 'codex-cli';
}

export function getProvider(name?: string): AiProvider {
  if (activeProvider && (!name || activeProvider.name === name)) {
    return activeProvider;
  }
  const providerName = name || resolveDefaultProviderName();
  const factory = providers[providerName];
  if (!factory) {
    throw new Error(`Unknown provider: ${providerName}. Available: ${Object.keys(providers).join(', ')}`);
  }
  activeProvider = factory();
  return activeProvider;
}

export function getPromptVersion(): string {
  // Import dynamically based on active provider
  return 'v1';
}
