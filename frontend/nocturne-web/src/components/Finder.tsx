import { useEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { Search, X } from 'lucide-react';
import { fold, useApp } from '../lib/app';
import { cn } from '../lib/cn';
import type { Film, Mood } from '../lib/types';
import { Frames, Poster } from './Poster';

type Hit = { kind: 'film'; film: Film } | { kind: 'mood'; mood: Mood };

interface FinderProps {
  onClose: () => void;
  onFilm: (film: Film) => void;
  // Leave out to look for films only.
  onMood?: (mood: Mood) => void;
  placeholder: string;
  // Films already there: shown, but not to pick.
  taken?: { ids: Set<string>; label: string };
}

export function Finder({ onClose, onFilm, onMood, placeholder, taken }: FinderProps) {
  const { films, moods } = useApp();
  const [q, setQ] = useState('');
  const [cursor, setCursor] = useState(0);
  const input = useRef<HTMLInputElement>(null);
  const list = useRef<HTMLUListElement>(null);

  useEffect(() => {
    input.current?.focus();
    const prev = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    return () => {
      document.body.style.overflow = prev;
    };
  }, []);

  const hits = useMemo<Hit[]>(() => {
    const s = fold(q.trim());
    const found: Hit[] = onMood ? moods.filter((m) => !s || fold(m.title).includes(s)).slice(0, s ? 5 : 0).map((mood) => ({ kind: 'mood', mood })) : [];
    const starts = (f: Film) => (fold(f.title).startsWith(s) ? 0 : 1);
    if (s) found.push(...films.filter((f) => fold(f.title).includes(s)).sort((a, b) => starts(a) - starts(b)).slice(0, 30).map((film): Hit => ({ kind: 'film', film })));
    return found;
  }, [q, films, moods, onMood]);

  useEffect(() => setCursor(0), [q]);
  useEffect(() => list.current?.querySelector('[aria-selected="true"]')?.scrollIntoView({ block: 'nearest' }), [cursor]);

  const pick = (h?: Hit) => {
    if (!h || (h.kind === 'film' && taken?.ids.has(h.film.id))) return;
    onClose();
    if (h.kind === 'film') onFilm(h.film);
    else onMood?.(h.mood);
  };

  return createPortal(
    <div className="fixed inset-0 z-[75] flex items-start justify-center px-3 pt-[calc(10px+env(safe-area-inset-top))] sm:px-4 sm:pt-[10vh]" role="dialog" aria-modal="true" aria-label={placeholder}>
      <div className="fade-in absolute inset-0 bg-black/70" onClick={onClose} />
      <div className="modal-in relative w-full max-w-[560px] overflow-hidden rounded-xl bg-surface shadow-modal">
        <div className="flex items-center gap-3 pl-5 pr-2 sm:pr-5">
          <Search size={18} className="text-mute" />
          <input
            ref={input}
            value={q}
            onChange={(e) => setQ(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Escape') onClose();
              else if (e.key === 'ArrowDown') setCursor((c) => Math.min(hits.length - 1, c + 1));
              else if (e.key === 'ArrowUp') setCursor((c) => Math.max(0, c - 1));
              else if (e.key === 'Enter') pick(hits[cursor]);
              else return;
              e.preventDefault();
              e.stopPropagation();
            }}
            placeholder={placeholder}
            aria-label={placeholder}
            className="h-14 w-full bg-transparent text-[16px] text-ink outline-none placeholder:text-faint"
          />
          <button type="button" onClick={onClose} aria-label="Close" className="grid h-11 w-11 shrink-0 place-items-center text-mute sm:hidden cursor-pointer">
            <X size={18} />
          </button>
        </div>
        {q.trim() && (
          <ul ref={list} role="listbox" className="max-h-[46dvh] overflow-y-auto overscroll-contain sm:max-h-[56vh] border-t border-line p-2">
            {hits.length === 0 && <li className="px-4 py-7 text-center text-[14px] text-mute">Nothing called that.</li>}
            {hits.map((h, i) => {
              const off = h.kind === 'film' && taken?.ids.has(h.film.id);
              return (
                <li key={h.kind === 'film' ? h.film.id : h.mood.slug} role="option" aria-selected={i === cursor}>
                  <button type="button" onMouseMove={() => setCursor(i)} onClick={() => pick(h)} disabled={off} className={cn('flex w-full items-center gap-3 rounded-md px-3 py-2 text-left cursor-pointer disabled:cursor-default disabled:opacity-50', i === cursor && 'bg-canvas')}>
                    {h.kind === 'film' ? <Poster id={h.film.id} className="h-11 w-[30px] rounded-[3px]" /> : <Frames ids={h.mood.top} className="h-11 w-[30px]" />}
                    <span className="min-w-0 flex-1 truncate text-[14.5px] font-medium">
                      {h.kind === 'film' ? h.film.title : h.mood.title}
                      {h.kind === 'film' && h.film.year && <span className="ml-1.5 font-normal text-faint">{h.film.year}</span>}
                    </span>
                    <span className="shrink-0 text-[12.5px] text-faint">{off ? taken?.label : h.kind === 'mood' ? `${h.mood.count} films` : ''}</span>
                  </button>
                </li>
              );
            })}
          </ul>
        )}
      </div>
    </div>,
    document.body,
  );
}
