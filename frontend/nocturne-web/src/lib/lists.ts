import type { Film } from './types';

// Ways to look over all films, each one a question about how well the moods are given.
export const FILM_LISTS: { id: string; label: string; empty: string; test: (f: Film) => boolean }[] = [
  { id: 'all', label: 'All', empty: 'No films yet.', test: () => true },
  { id: 'none', label: 'No moods', empty: 'Every film has a mood.', test: (f) => f.moods.length === 0 },
  { id: 'mixed', label: 'Three or more', empty: 'No film has three moods yet.', test: (f) => f.moods.length > 2 },
  { id: 'mine', label: 'Changed by you', empty: 'You haven’t changed any film yet.', test: (f) => f.corrected },
];

export type Seen = 'all' | 'yes' | 'no';
export const SEEN: { id: Seen; label: string }[] = [
  { id: 'all', label: 'All' },
  { id: 'yes', label: 'Seen' },
  { id: 'no', label: 'Not seen' },
];
export const seenTest = (seen: Seen) => (f: { played: boolean }) => seen === 'all' || f.played === (seen === 'yes');
