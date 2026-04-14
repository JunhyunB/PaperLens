import { NextRequest, NextResponse } from 'next/server';
import { getDocument, getLatestTranslationsByDoc, getTranslationsByDoc } from '@/lib/db/queries';
import { getProvider, getPromptVersion } from '@/lib/providers';

export async function GET(
  _request: NextRequest,
  { params }: { params: Promise<{ id: string }> }
) {
  const { id } = await params;
  const doc = getDocument(id);
  if (!doc) {
    return NextResponse.json({ error: 'Document not found' }, { status: 404 });
  }

  const provider = getProvider();
  const promptVersion = getPromptVersion();
  const preferredTranslations = getTranslationsByDoc(id, provider.name, promptVersion);
  const translations =
    preferredTranslations.length > 0 ? preferredTranslations : getLatestTranslationsByDoc(id);

  return NextResponse.json({ translations });
}
