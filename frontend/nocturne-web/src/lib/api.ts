import type {
  CoverageStatus,
  DiscoveredServer,
  EnrichmentRow,
  EnrichmentSummary,
  Film,
  FilmDetail,
  JellyfinConnectResult,
  JellyfinTestResult,
  LooksStatus,
  Mood,
  MoodDetail,
  MoodStatus,
  OnboardingStatus,
  SettingsInfo,
  Taste,
  Spending,
  SyncStatus,
  WorklistFilter,
} from './types';

const API = '/api/v1';

// Non-2xx responses. `message` is the server's own message when the body is the usual
// `{ error, message }` JSON, else the raw body.
export class ApiError extends Error {
  status: number;

  constructor(status: number, body: string) {
    super(describe(body));
    this.name = 'ApiError';
    this.status = status;
  }
}

function describe(body: string): string {
  try {
    const j = JSON.parse(body) as { message?: unknown; error?: unknown };
    if (typeof j.message === 'string' && j.message) return j.message;
    if (typeof j.error === 'string' && j.error) return j.error;
  } catch {
    // not JSON
  }
  return body;
}

async function request<T>(path: string, init?: RequestInit): Promise<T> {
  const res = await fetch(API + path, {
    headers: { 'Content-Type': 'application/json' },
    ...init,
  });
  if (!res.ok) throw new ApiError(res.status, await res.text());
  if (res.status === 204) return undefined as T;
  return res.json() as Promise<T>;
}

function get<T>(path: string): Promise<T> {
  return request<T>(path, { method: 'GET' });
}

// A GET that resolves to null on 404, for per-film rows that may not exist yet.
async function getOrNull<T>(path: string): Promise<T | null> {
  try {
    return await get<T>(path);
  } catch (e) {
    if (e instanceof ApiError && e.status === 404) return null;
    throw e;
  }
}

function post<T = unknown>(path: string, body?: unknown): Promise<T> {
  return request<T>(path, {
    method: 'POST',
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

function put<T = unknown>(path: string, body?: unknown): Promise<T> {
  return request<T>(path, {
    method: 'PUT',
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

function del<T = unknown>(path: string): Promise<T> {
  return request<T>(path, { method: 'DELETE' });
}

// Fire-and-forget; doesn't throw on non-2xx. For endpoints where the caller
// intentionally doesn't await (e.g. starting a sync + polling its status).
function postVoid(path: string): void {
  fetch(API + path, { method: 'POST', headers: { 'Content-Type': 'application/json' } }).catch(
    () => {},
  );
}

const enc = encodeURIComponent;

export const api = {
  moods: {
    list: () => get<{ moods: Mood[] }>('/moods').then((r) => r.moods),
    get: (slug: string) => get<MoodDetail>(`/moods/${enc(slug)}`),
    add: (body: { title: string; ask: string; test: string }) => post<Mood>('/moods', body),
    save: (slug: string, body: { title: string; ask: string; test: string }) => put<Mood>(`/moods/${enc(slug)}`, body),
    remove: (slug: string) => del<void>(`/moods/${enc(slug)}`),
  },
  films: {
    list: () => get<{ films: Film[] }>('/films'),
    get: (id: string) => get<FilmDetail>(`/films/${enc(id)}`),
    // The owner's word on one film: it has this mood, or it hasn't.
    give: (id: string, slug: string) => put<FilmDetail>(`/films/${enc(id)}/moods/${enc(slug)}`),
    take: (id: string, slug: string) => del<FilmDetail>(`/films/${enc(id)}/moods/${enc(slug)}`),
  },
  engine: {
    status: () => get<MoodStatus>('/admin/moods/status'),
    run: (body: { moods?: string[]; resume?: boolean }) => post<MoodStatus>('/admin/moods/run', body),
    cancel: () => post<MoodStatus>('/admin/moods/cancel'),
    goBack: () => post<MoodStatus>('/admin/moods/go-back'),
    taste: () => get<Taste>('/admin/moods/taste'),
    follow: (letterboxd: string) => post<Taste>('/admin/moods/taste', { letterboxd }),
  },
  // Who is in the films and their small pictures: what is being done, and how much is ready.
  looks: {
    status: () => get<LooksStatus>('/admin/looks/status'),
  },
  settings: {
    info: () => get<SettingsInfo>('/settings/info'),
    saveAnthropicKey: (key: string) => post('/settings/keys', { anthropic_api_key: key }),
    saveOmdbKey: (key: string) => post('/settings/keys', { omdb_api_key: key }),
    saveJellyfin: (url: string, username: string, password: string) =>
      post<JellyfinConnectResult>('/settings/jellyfin', {
        jellyfin_url: url,
        jellyfin_username: username,
        jellyfin_password: password,
      }),
    spending: () => get<Spending>('/settings/models'),
    saveSpending: (update: { monthly_budget_usd?: number; model_fallback?: boolean }) => post<Spending>('/settings/models', update),
  },
  sync: {
    status: () => get<SyncStatus>('/sync/status'),
    trigger: () => postVoid('/sync/jellyfin'),
    testConnection: () => post<JellyfinTestResult>('/sync/test-connection'),
  },
  jellyfin: {
    discover: () => post<{ servers: DiscoveredServer[] }>('/jellyfin/discover'),
  },
  onboarding: {
    status: () => get<OnboardingStatus>('/onboarding/status'),
  },
  // Story sources: Wikipedia plot, reception and awards per film, and the coverage run that
  // fills them for the whole library.
  enrichment: {
    coverageStart: () => post<CoverageStatus>('/admin/enrichment/coverage'),
    coverageStatus: () => get<CoverageStatus>('/admin/enrichment/coverage/status'),
    coverageCancel: () => post<CoverageStatus>('/admin/enrichment/coverage/cancel'),
    summary: () => get<EnrichmentSummary>('/admin/enrichment/summary'),
    worklist: (filter: WorklistFilter) =>
      get<{ items: EnrichmentRow[] }>(`/admin/enrichment/worklist?filter=${filter}`),
    get: (jellyfinId: string) => getOrNull<EnrichmentRow>(`/admin/enrichment/${enc(jellyfinId)}`),
    overridePage: (jellyfinId: string, site: string, title: string) =>
      put<EnrichmentRow>(`/admin/enrichment/${enc(jellyfinId)}/page`, {
        wiki_site: site,
        wiki_title: title,
      }),
    refresh: (jellyfinId: string) => post<EnrichmentRow>(`/admin/enrichment/${enc(jellyfinId)}/refresh`),
    synopsis: (jellyfinId: string) => post<EnrichmentRow>(`/admin/enrichment/${enc(jellyfinId)}/synopsis`),
  },
  link: {
    // Best-effort LAN-routable URL the mobile app can hit. Returns
    // `{ url: null }` when the host has no usable IPv4 LAN interface — the
    // caller should fall back to `window.location.origin`.
    lanAddress: () => get<{ url: string | null }>('/admin/lan-address'),
  },
  data: {
    export: () => get<unknown>('/data/export'),
    import: (backup: unknown) => post('/data/import', backup),
  },
};

// Build a URL for the poster proxy. Returns image bytes (or 404 → img onError).
export function posterUrl(jellyfinId: string, size: 'thumb' | 'medium' | 'full' = 'medium'): string {
  return `${API}/movies/${encodeURIComponent(jellyfinId)}/poster?size=${size}`;
}

// Version endpoint lives outside the /api/v1 prefix.
export async function fetchVersion(): Promise<string | null> {
  try {
    const res = await fetch('/version', { headers: { 'Content-Type': 'application/json' } });
    if (!res.ok) return null;
    const j = (await res.json()) as { version?: string };
    return typeof j.version === 'string' ? j.version : null;
  } catch {
    return null;
  }
}
