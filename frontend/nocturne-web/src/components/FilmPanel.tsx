import { useEffect, useRef, useState } from 'react';
import type { ReactNode } from 'react';
import { ChevronDown, ChevronLeft, ChevronRight, Plus, RotateCcw, X } from 'lucide-react';
import { api } from '../lib/api';
import { sentence, useApp } from '../lib/app';
import { cn } from '../lib/cn';
import { href } from '../lib/route';
import { useSwipe } from '../lib/swipe';
import type { FilmDetail, FilmMood } from '../lib/types';
import { Light } from './Light';
import { Blank } from './Loading';
import { Frames, Poster } from './Poster';
import { StorySource } from './StorySource';
import { beside } from './Wall';

// Everything Nocturne thinks about one film, and why. Beside the wall where there is room, over it where not.
export function FilmPanel({ id, onClose }: { id: string; onClose: () => void }) {
  const { moods, films, give, take, revision, say, wide, openFilm } = useApp();
  const [loaded, setLoaded] = useState<FilmDetail | null>(null);
  const [adding, setAdding] = useState(false);
  const [story, setStory] = useState(false);
  const sheet = useRef<HTMLDivElement>(null);
  const page = useRef<HTMLDivElement>(null);

  useEffect(() => {
    let gone = false;
    api.films
      .get(id)
      .then((f) => !gone && setLoaded(f))
      .catch((e: unknown) => {
        if (gone) return;
        say(e instanceof Error ? e.message : 'That film could not be opened', 'error');
        onClose();
      });
    return () => {
      gone = true;
    };
  }, [id, revision, say, onClose]);
  useEffect(() => {
    setAdding(false);
    page.current?.scrollTo(0, 0);
  }, [id]);

  useEffect(() => {
    const key = (e: KeyboardEvent) => e.key === 'Escape' && !document.querySelector('[aria-modal="true"]:not([data-film-sheet])') && onClose();
    window.addEventListener('keydown', key);
    const prev = document.body.style.overflow;
    if (!wide) document.body.style.overflow = 'hidden';
    return () => {
      window.removeEventListener('keydown', key);
      document.body.style.overflow = prev;
    };
  }, [onClose, wide]);

  const step = (by: 1 | -1) => {
    const next = beside(id, by);
    if (next) openFilm(next);
    return !!next;
  };
  useSwipe(sheet, { onDown: onClose, onSide: step }, !wide);

  // The title and poster are known at once, the rest a moment later.
  const film = loaded?.id === id ? loaded : null;
  const known = film ?? films.find((f) => f.id === id);
  const has = new Set(film?.moods.map((m) => m.slug));
  const missed = film?.traces.filter((m) => m.strength !== 'trace') ?? [];
  const traces = film?.traces.filter((m) => m.strength === 'trace') ?? [];
  const off = (m: FilmMood) => ({ label: `Take ${m.title} off this film`, icon: <X size={16} />, onAct: () => void take(film!, m.slug) });

  const body = (
    <div data-slide className="relative isolate px-5 pb-[calc(48px+env(safe-area-inset-bottom))] pt-5 max-sm:pt-7">
      <Light ids={[id]} className="absolute inset-x-0 top-0 -z-10 h-[250px] opacity-60 max-sm:rounded-t-2xl" />
      <div aria-hidden className="absolute inset-x-0 top-0 -z-10 h-[251px] bg-linear-to-b from-surface/30 to-surface" />
      <div className="flex items-end gap-4">
        <Poster key={id} id={id} size="medium" className="h-[156px] w-[104px] rounded-md" />
        <div className="min-w-0">
          <h2 className="text-[20px] font-semibold leading-[1.15] tracking-[-0.5px] [overflow-wrap:anywhere]">{known?.title}</h2>
          <p className="mt-1.5 text-ink-2">{known && [known.year, known.played ? 'seen' : 'not seen yet'].filter(Boolean).join(', ')}</p>
        </div>
      </div>

      {!film ? (
        <div role="status" aria-label="Loading" className="mt-6 space-y-3">
          {['w-full', 'w-11/12', 'w-2/3'].map((w) => (
            <Blank key={w} className={`h-3.5 ${w}`} />
          ))}
          <Blank className="!mt-10 h-14 w-full" />
          <Blank className="h-14 w-full" />
        </div>
      ) : (
        <div key={film.id} className="fade-in">
          {film.feel && (
            <p className="mt-5 text-[14px] leading-[1.55] text-ink-2">
              {film.feel}
              {!film.sure && <span className="text-mute"> There was little to go on for this film, so this may be off.</span>}
            </p>
          )}

          {film.moods.length === 0 && <p className="mt-7 border-y border-line-2/70 py-4 text-mute">{film.read ? 'No mood. It didn’t truly fit any of them.' : 'This film hasn’t been read yet, so it has no mood.'}</p>}
          {film.moods.length > 0 && (
            <Section title="Its moods">
              {film.moods.map((m) => (
                <MoodRow key={m.slug} mood={m} size={m.strength === 'core' ? 'big' : undefined} {...off(m)} />
              ))}
            </Section>
          )}
          <button type="button" onClick={() => setAdding((v) => !v)} aria-expanded={adding} className="mt-4 h-11 w-full rounded-md bg-canvas font-medium hover:bg-canvas-2 cursor-pointer lg:h-10">
            {adding ? 'Never mind' : 'Add a mood'}
          </button>
          {adding && (
            <ul className="rise mt-2">
              {moods
                .filter((m) => !has.has(m.slug))
                .map((m) => (
                  <li key={m.slug}>
                    <button type="button" title={m.ask} onClick={() => { setAdding(false); void give(film, m.slug); }} className="flex h-12 w-full items-center gap-3 rounded-md px-2 text-left text-[15px] hover:bg-canvas cursor-pointer lg:h-10 lg:text-[13.5px]">
                      <Frames ids={m.top} className="h-[23px] w-[34px]" />
                      {m.title}
                    </button>
                  </li>
                ))}
            </ul>
          )}

          {[{ title: 'Just missed', rows: missed }, { title: 'Only a trace', rows: traces }].map(
            ({ title, rows }) =>
              rows.length > 0 && (
                <Section key={title} title={title}>
                  {rows.map((m) => (
                    <MoodRow key={m.slug} mood={m} size="faint" label={`${m.title} does count`} icon={<Plus size={16} />} onAct={() => void give(film, m.slug)} />
                  ))}
                </Section>
              ),
          )}
          {film.removed.length > 0 && (
            <Section title="You took off">
              {film.removed.map((m) => (
                <MoodRow key={m.slug} mood={{ ...m, why: '', owner: false }} size="faint" label={`Put ${m.title} back`} icon={<RotateCcw size={15} />} onAct={() => void give(film, m.slug)} />
              ))}
            </Section>
          )}

          <button type="button" onClick={() => setStory((v) => !v)} aria-expanded={story} className="mt-7 flex h-12 w-full items-center justify-between border-t border-line-2 text-left text-mute hover:text-ink cursor-pointer">
            Where its story comes from
            <ChevronDown size={16} className={story ? 'rotate-180' : ''} />
          </button>
          {story && (
            <div className="pt-1">
              {film.standing && <p className="mb-4 leading-relaxed text-ink-2">{film.standing}</p>}
              <StorySource jellyfinId={film.id} title={film.title} year={film.year} />
            </div>
          )}
        </div>
      )}
    </div>
  );

  if (wide)
    return (
      <aside ref={page} aria-label={known?.title ?? 'Film'} className="pane h-dvh overflow-y-auto overflow-x-hidden border-l border-line bg-surface">
        {body}
      </aside>
    );
  const round = 'grid h-11 w-11 place-items-center rounded-full bg-black/45 text-white backdrop-blur-md transition active:bg-black disabled:opacity-35 cursor-pointer';
  return (
    <div className="fixed inset-0 z-[60] flex items-end justify-center sm:justify-end" role="dialog" aria-modal="true" data-film-sheet aria-label={known?.title ?? 'Film'}>
      <div className="fade-in absolute inset-0 bg-black/70" onClick={onClose} />
      {/* The buttons stay while the film under them scrolls. */}
      <div className="sheet-in relative flex h-[90dvh] w-full flex-col overflow-hidden rounded-t-2xl bg-surface sm:h-dvh sm:w-[400px] sm:rounded-none" ref={sheet}>
        <span aria-hidden className="absolute left-1/2 top-2 z-10 h-[5px] w-9 -translate-x-1/2 rounded-full bg-white/45 sm:hidden" />
        <div className="absolute right-3 top-4 z-10 flex gap-1.5">
          <button type="button" onClick={() => step(-1)} disabled={!beside(id, -1)} aria-label="The film before" className={round}>
            <ChevronLeft size={19} />
          </button>
          <button type="button" onClick={() => step(1)} disabled={!beside(id, 1)} aria-label="The next film" className={round}>
            <ChevronRight size={19} />
          </button>
          <button type="button" onClick={onClose} aria-label="Close" className={round}>
            <X size={18} />
          </button>
        </div>
        <div ref={page} className="min-h-0 flex-1 overflow-y-auto overflow-x-hidden overscroll-contain">
          {body}
        </div>
      </div>
    </div>
  );
}

function Section({ title, children }: { title: string; children: ReactNode }) {
  return (
    <section className="mt-7">
      <h3 className="pb-2 font-medium text-mute">{title}</h3>
      <div className="divide-y divide-line-2/70 border-y border-line-2/70">{children}</div>
    </section>
  );
}

// How much of the film a mood is shows in its size.
function MoodRow({ mood, size, label, icon, onAct }: { mood: FilmMood; size?: 'big' | 'faint'; label: string; icon: ReactNode; onAct: () => void }) {
  const why = sentence(mood.why) || (mood.owner ? 'You added it' : '');
  return (
    <div className="flex items-start gap-2 py-3">
      <a href={href('moods', mood.slug)} className="group min-w-0 flex-1">
        <b className={cn('block leading-snug group-hover:underline group-hover:underline-offset-4', size === 'big' ? 'text-[17px] font-semibold tracking-[-0.35px]' : 'text-[14px] font-semibold', size === 'faint' && 'text-ink-2')}>{mood.title}</b>
        {why && <span className="mt-0.5 block leading-[1.4] text-mute">{why}</span>}
        {mood.why && mood.owner && <span className="mt-0.5 block text-[12.5px] text-faint">You chose this too</span>}
      </a>
      <button type="button" onClick={onAct} aria-label={label} title={label} className="-my-1 -mr-3 grid h-11 w-11 shrink-0 place-items-center rounded-md text-faint transition hover:bg-canvas-2 hover:text-ink active:bg-canvas-2 cursor-pointer lg:-mr-2 lg:h-9 lg:w-9">
        {icon}
      </button>
    </div>
  );
}
