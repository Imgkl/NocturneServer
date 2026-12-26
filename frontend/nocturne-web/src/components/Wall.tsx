import { useEffect, useRef } from 'react';
import type { ReactNode } from 'react';
import { useApp } from '../lib/app';
import { cn } from '../lib/cn';
import { Poster } from './Poster';

export type TileFilm = { id: string; title: string; year?: number; played: boolean };
export type TileAction = { label: string; icon: ReactNode; run: () => void };

export const wallCls = 'grid grid-cols-2 gap-x-3.5 gap-y-6 sm:grid-cols-[repeat(auto-fill,minmax(148px,1fr))] sm:gap-x-4';

export function Tile({ film, note, faint, action }: { film: TileFilm; note?: ReactNode; faint?: boolean; action?: TileAction }) {
  const { openFilm, film: open } = useApp();
  const on = open === film.id;
  const ref = useRef<HTMLLIElement>(null);
  useEffect(() => {
    if (on) ref.current?.scrollIntoView({ block: 'nearest' });
  }, [on]);
  return (
    <li ref={ref} className="lazy-tile group relative scroll-my-6 max-lg:scroll-mt-20">
      <button type="button" data-film={film.id} onClick={() => openFilm(film.id)} aria-pressed={on} className="block w-full rounded-md text-left transition-opacity focus-visible:outline-offset-4 active:opacity-70 cursor-pointer">
        {/* The ring is inside the poster: a tile clips what sticks out of it. */}
        <span className="relative block">
          <Poster id={film.id} size="medium" className={cn('aspect-[2/3] w-full rounded-md transition duration-200', faint && !on && 'opacity-45 group-hover:opacity-100')} />
          <span aria-hidden className={cn('absolute inset-0 rounded-md', on ? 'picked' : 'frame')} />
        </span>
        <span className="mt-2.5 block text-[13.5px] font-semibold leading-snug [overflow-wrap:anywhere]">{film.title}</span>
        {note && <span className="mt-0.5 block text-[13px] leading-[1.4] text-mute">{note}</span>}
      </button>
      {action && (
        <button
          type="button"
          onClick={action.run}
          aria-label={`${film.title}: ${action.label}`}
          title={action.label}
          className="absolute right-2 top-2 grid h-8 w-8 place-items-center rounded-md bg-black/75 text-white opacity-0 transition hover:bg-black focus-visible:opacity-100 group-hover:opacity-100 cursor-pointer [@media(hover:none)]:hidden"
        >
          {action.icon}
        </button>
      )}
    </li>
  );
}

// The film before or after this one, as they stand on the page.
export function beside(film: string, step: 1 | -1): string | undefined {
  const all = [...document.querySelectorAll<HTMLElement>('main [data-film]')].filter((el) => el.offsetParent);
  const at = all.findIndex((el) => el.dataset.film === film);
  return at < 0 ? undefined : all[at + step]?.dataset.film;
}

// Left and right walk through the films on the page while one is open.
export function useArrows() {
  const { film, openFilm } = useApp();
  useEffect(() => {
    if (!film) return;
    const key = (e: KeyboardEvent) => {
      if ((e.key !== 'ArrowRight' && e.key !== 'ArrowLeft') || e.metaKey || e.ctrlKey || e.altKey) return;
      if (/^(INPUT|TEXTAREA|SELECT)$/.test((e.target as HTMLElement)?.tagName) || document.querySelector('[aria-modal="true"]:not([data-film-sheet])')) return;
      const next = beside(film, e.key === 'ArrowRight' ? 1 : -1);
      if (!next) return;
      e.preventDefault();
      openFilm(next);
    };
    window.addEventListener('keydown', key);
    return () => window.removeEventListener('keydown', key);
  }, [film, openFilm]);
}
