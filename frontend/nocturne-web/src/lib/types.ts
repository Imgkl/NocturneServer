// How much of a film a mood is. A `trace` never counts as one of its moods.
export type Strength = 'core' | 'strong' | 'trace';

export type Mood = {
  slug: string;
  title: string;
  // The mood in one sentence, as a person would ask for it.
  ask: string;
  // What a film needs to count; empty when the sentence says enough.
  test: string;
  count: number;
  unseen: number;
  top: string[];
  // False for a new mood until every film was read for it.
  read: boolean;
};

export type MoodFilm = { id: string; title: string; year?: number; played: boolean; strength?: Strength; rank?: number; why: string; owner: boolean };
export type MoodDetail = { mood: Mood; films: MoodFilm[]; traces: MoodFilm[]; removed: MoodFilm[] };

export type Held = { slug: string; strength?: Strength; owner: boolean };
export type Film = { id: string; title: string; year?: number; played: boolean; moods: Held[]; read: boolean; corrected: boolean };

export type FilmMood = { slug: string; title: string; strength?: Strength; rank?: number; why: string; owner: boolean };
export type FilmDetail = {
  id: string;
  title: string;
  year?: number;
  played: boolean;
  read: boolean;
  feel: string;
  touches: string;
  standing: string;
  sure: boolean;
  moods: FilmMood[];
  traces: FilmMood[];
  removed: FilmMood[];
};

export type MoodRun = {
  running: boolean;
  status?: string;
  total: number;
  processed: number;
  error?: string;
  moods?: string[];
  finishedAt?: string;
  costUsd: number;
};

export type MoodStatus = {
  films: number;
  read: number;
  withoutMood: number;
  notesMissing: number;
  run?: MoodRun;
  unfinished: boolean;
  canGoBack: boolean;
  own: number;
  ownAgreed: number;
  removed: number;
  budget?: number;
  spent: number;
  fullCost: number;
  oneCost: number;
  newCost: number;
};

// What the owner thinks of films, from their Letterboxd.
export type Taste = { letterboxd: string; films: { title: string; year?: number; rating?: number }[]; lists: string[]; checkedAt?: string };

export type Spending = { monthly_budget_usd?: number | null; budget_spent_usd: number; model_fallback: boolean; enrichment: EnrichmentSummary };

// Where a film's story comes from. `model` was looked up on the web by AI.
export type EnrichmentSource = 'wikipedia' | 'wikipedia_other_lang' | 'model' | 'none';

export type EnrichmentBucket =
  | 'english_plot'
  | 'other_lang_plot'
  | 'model_synopsis'
  | 'no_plot'
  | 'unresolved'
  | 'error';

export type EnrichmentRow = {
  jellyfinId: string;
  imdbId?: string;
  tmdbId?: string;
  wikidataQid?: string;
  // Wikimedia site id: enwiki, tawiki, …
  wikiSite?: string;
  wikiTitle?: string;
  wikiTitleOverride?: string;
  source: EnrichmentSource;
  unverified: boolean;
  plotFound: boolean;
  // Only the per-film route returns the texts.
  plotText?: string;
  receptionText?: string;
  leadText?: string;
  awardsJson?: string;
  omdbAwards?: string;
  inputHash?: string;
  enrichVersion: number;
  fetchedAt?: string;
  error?: string;
  bucket: EnrichmentBucket;
};

export type EnrichmentSummary = Partial<Record<EnrichmentBucket | 'total' | 'unverified', number>>;

export type WorklistFilter = 'no_plot' | 'unresolved' | 'other_lang' | 'unverified' | 'error';

export type CoverageStatus = {
  running: boolean;
  runId?: string;
  status?: string;
  total: number;
  processed: number;
  stats: Partial<Record<EnrichmentBucket, number>>;
  startedAt?: string;
  finishedAt?: string;
  cancelRequested: boolean;
  error?: string;
};

// How far going through the films is. `later` failed and is tried again, `none` can't have any.
type LooksPart = { ready: number; inLine: number; later: number; none: number };
export type LooksCount = { total: number; people: LooksPart; previews: LooksPart };
export type LooksStatus = {
  doing?: {
    state: 'starting' | 'working' | 'waiting' | 'idle';
    work?: { id?: string; kind?: 'Movie' | 'Series' | 'Season' | 'Episode'; part: 'pictures' | 'film' | 'previews' | 'people' | 'casts' };
    why?: 'playing' | 'paused' | 'jellyfin' | 'looker' | 'busy' | 'trouble';
    until?: string;
    since: string;
  };
  isLearning: boolean;
  films: LooksCount;
  episodes: LooksCount;
};

export type SyncStatus = {
  isRunning: boolean;
  lastSyncAt?: string;
  lastSyncDuration?: number;
  moviesFound: number;
  moviesUpdated: number;
  moviesDeleted: number;
  errors: string[];
};

export type SettingsInfo = {
  jellyfin_url: string;
  jellyfin_api_key_set: boolean;
  jellyfin_user_id: string;
  jellyfin_username?: string;
  anthropic_key_set: boolean;
  omdb_key_set: boolean;
};

export type JellyfinTestResult = {
  success: boolean;
  error?: string;
  userId?: string;
  serverName?: string;
  version?: string;
  localAddress?: string;
};

export type JellyfinConnectResult = {
  success: boolean;
  error?: string;
  serverName?: string;
  version?: string;
  localAddress?: string;
};

export type DiscoveredServer = {
  id: string;
  name: string;
  address: string;
  version?: string;
};

export type OnboardingStatus = {
  configured: boolean;
  has_jellyfin: boolean;
  has_anthropic_key: boolean;
  has_omdb_key: boolean;
};
