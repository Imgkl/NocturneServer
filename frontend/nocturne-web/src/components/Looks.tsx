import { useEffect, useState } from 'react';
import { api } from '../lib/api';
import { plural, useApp } from '../lib/app';
import { timeAgo } from '../lib/enrichment';
import type { Film, LooksCount, LooksStatus } from '../lib/types';

// What the server is doing to the films, asked again and again while the page can be seen.
export function useLooks(everySeconds: number): LooksStatus | null {
  const [looks, setLooks] = useState<LooksStatus | null>(null);
  useEffect(() => {
    const ask = () => {
      if (!document.hidden) api.looks.status().then(setLooks).catch(() => setLooks(null));
    };
    ask();
    const t = window.setInterval(ask, everySeconds * 1000);
    document.addEventListener('visibilitychange', ask);
    return () => {
      window.clearInterval(t);
      document.removeEventListener('visibilitychange', ask);
    };
  }, [everySeconds]);
  return looks;
}

const time = (iso: string) => new Date(iso).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });

// In words what it does now, or why it waits. The server says so itself; nothing here is guessed from what is missing.
export function describeLooks({ doing, isLearning, films, episodes }: LooksStatus, library: Film[]): { title: string; help: string } {
  if (!doing) return { title: 'Not set up', help: 'The part that looks at films isn’t part of this server.' };
  const { state, work, why, until, since } = doing;
  if (state === 'working' && work) {
    const film = work.kind === 'Episode' ? 'an episode' : (library.find((f) => f.id === work.id)?.title ?? 'a film');
    const began = `Started ${timeAgo(since) ?? 'just now'}. It stops when somebody presses play.`;
    if (work.part === 'previews') return { title: `Going through ${film}`, help: began };
    if (work.part === 'people') return { title: `Finding out who is in ${film}`, help: began };
    if (work.part === 'film') return { title: `Reading the colours of ${film}`, help: began };
    if (work.part === 'casts') return { title: 'Checking the casts for changes', help: 'Once a day.' };
    return { title: 'Looking at new pictures', help: 'Posters, backgrounds and logos.' };
  }
  if (state === 'waiting') {
    if (why === 'playing') return { title: 'Waiting while somebody watches', help: 'It goes on by itself afterwards.' };
    if (why === 'paused') return { title: 'Waiting, a film is paused', help: until ? `It goes on when that film is closed, or at ${time(until)}.` : 'It goes on when that film is closed.' };
    if (why === 'jellyfin') return { title: 'Waiting for Jellyfin', help: 'It doesn’t say whether somebody is watching, so nothing is started.' };
    if (why === 'looker') return { title: 'Not running', help: 'The part that looks at films isn’t answering. It is asked again every few seconds.' };
    if (why === 'busy') return { title: 'Waiting for room', help: 'There is too little memory free right now. It tries again by itself.' };
    return { title: 'Something went wrong', help: 'It tries again by itself. The server’s log says more.' };
  }
  if (state === 'starting') return { title: 'Starting', help: 'It looks for what is left to do.' };
  if (!isLearning) return { title: 'Turned off', help: 'NOCTURNE_LEARN=on on the server turns it on.' };
  if (films.people.later + films.previews.later + episodes.people.later + episodes.previews.later > 0) return { title: 'Done for now', help: 'What didn’t work is tried again later.' };
  return { title: 'Nothing left to do', help: 'New films are gone through when they arrive.' };
}

// One line for each thing that is made, films in front and episodes after them.
export function countLooks(films: LooksCount, episodes: LooksCount, what: 'people' | 'previews'): string {
  const all = [films[what], episodes[what]];
  const later = [all[0].later > 0 && plural(all[0].later, 'film'), all[1].later > 0 && plural(all[1].later, 'episode')].filter(Boolean).join(' and ');
  const none = all[0].none + all[1].none;
  return [
    episodes.total > 0 && `${all[1].ready} of ${plural(episodes.total, 'episode')}.`,
    later && `${later} didn’t work and ${all[0].later + all[1].later === 1 ? 'is' : 'are'} tried again later.`,
    none > 0 && `${none} can’t have any.`,
  ]
    .filter(Boolean)
    .join(' ');
}

// At the foot of the lists, for as long as there is something left to go through.
export function useLooksFoot(): { title: string; text: string; part: number } | null {
  const { films } = useApp();
  const looks = useLooks(15);
  if (!looks?.doing || !looks.isLearning) return null;
  const counts = [looks.films, looks.episodes];
  if (counts.every((c) => c.people.inLine + c.previews.inLine === 0)) return null;
  const { ready } = looks.films.people;
  return { title: describeLooks(looks, films).title, text: `Faces and previews, ${ready} of ${plural(looks.films.total, 'film')} ready.`, part: ready / Math.max(1, looks.films.total) };
}
