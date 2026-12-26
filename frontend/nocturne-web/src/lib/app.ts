import { createContext, useContext, useEffect, useState } from 'react';
import type { Dispatch, SetStateAction } from 'react';
import type { Say } from '../ui/Toast';
import type { Film, Mood, MoodStatus } from './types';

export interface AppState {
  moods: Mood[];
  films: Film[];
  status: MoodStatus;
  say: Say;
  // The film beside the wall. A function gets the one open now.
  film: string | null;
  openFilm: Dispatch<SetStateAction<string | null>>;
  // There is room for the film beside the wall.
  wide: boolean;
  // Reads moods, films and status again after something changed.
  refresh: () => Promise<void>;
  // The owner's word on one film. Both offer an undo.
  give: (film: { id: string; title: string }, slug: string) => Promise<void>;
  take: (film: { id: string; title: string }, slug: string) => Promise<void>;
  // Opens the confirmation with the price; nothing is spent before it is confirmed.
  askToRun: (what: RunRequest) => void;
  // Goes up by one whenever films or moods were read again, for pages that hold details of their own.
  revision: number;
}

export type RunRequest = { kind: 'all' } | { kind: 'resume' } | { kind: 'mood'; mood: Mood };

export const AppContext = createContext<AppState | null>(null);

export function useApp(): AppState {
  const app = useContext(AppContext);
  if (!app) throw new Error('useApp outside of App');
  return app;
}

export const money = (n: number) => `$${n.toFixed(2)}`;
export const plural = (n: number, one: string, many = `${one}s`) => `${n.toLocaleString()} ${n === 1 ? one : many}`;
// Titles compared without accents or case.
export const fold = (s: string) => s.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
export const sentence = (s: string) => (s ? s[0].toUpperCase() + s.slice(1) : s);

const WIDE = '(min-width: 1200px)';
export function useWide(): boolean {
  const [wide, setWide] = useState(() => matchMedia(WIDE).matches);
  useEffect(() => {
    const m = matchMedia(WIDE);
    const f = () => setWide(m.matches);
    m.addEventListener('change', f);
    return () => m.removeEventListener('change', f);
  }, []);
  return wide;
}
