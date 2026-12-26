import { useEffect, useState } from 'react';
import type { ReactNode } from 'react';
import { ChevronRight, Plus, RotateCcw, X } from 'lucide-react';
import { api } from '../lib/api';
import { plural, sentence, useApp } from '../lib/app';
import { SEEN, type Seen, seenTest } from '../lib/lists';
import { href } from '../lib/route';
import type { Mood, MoodDetail, MoodFilm } from '../lib/types';
import { Finder } from '../components/Finder';
import { Light } from '../components/Light';
import { BlankWall } from '../components/Loading';
import { MoodEditor } from '../components/MoodEditor';
import { Frames } from '../components/Poster';
import { Tile, useArrows, wallCls } from '../components/Wall';
import { Seg } from '../ui/Seg';

// One mood: its films, best answer first, then the ones that were left out and why.
export function MoodPage({ mood }: { mood: Mood }) {
  const { moods, say, give, take, askToRun, revision, status, openFilm, wide } = useApp();
  const [detail, setDetail] = useState<MoodDetail | null>(null);
  const [editing, setEditing] = useState(false);
  const [adding, setAdding] = useState(false);
  const [seen, setSeen] = useState<Seen>('all');
  useArrows();

  useEffect(() => {
    let gone = false;
    api.moods
      .get(mood.slug)
      .then((d) => !gone && setDetail(d))
      .catch((e: unknown) => !gone && say(e instanceof Error ? e.message : 'That mood could not be opened', 'error'));
    return () => {
      gone = true;
    };
  }, [mood.slug, revision, say]);

  // With room beside the wall, a mood opens on its first film. One that is open and belongs here stays.
  const first = detail?.films[0]?.id;
  useEffect(() => {
    if (wide && detail && first) openFilm((now) => (now && [...detail.films, ...detail.traces, ...detail.removed].some((f) => f.id === now) ? now : first));
    // Only when another mood was opened, not after each change to this one.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [wide, !detail]);

  const keep = (rows: MoodFilm[] = []) => rows.filter(seenTest(seen));
  const films = keep(detail?.films);
  const missed = keep(detail?.traces).filter((f) => f.strength !== 'trace');
  const traces = keep(detail?.traces).filter((f) => f.strength === 'trace');
  const removed = detail?.removed ?? [];
  const off = (f: MoodFilm) => ({ label: `not ${mood.title}`, icon: <X size={16} />, run: () => void take(f, mood.slug) });
  const on = (f: MoodFilm, icon: ReactNode) => ({ label: `it is ${mood.title}`, icon, run: () => void give(f, mood.slug) });
  const note = (f: MoodFilm) => sentence(f.why) || (f.owner ? 'You added it' : '');
  const counts: Record<Seen, number> = { all: mood.count, yes: mood.count - mood.unseen, no: mood.unseen };
  const next = moods[(moods.findIndex((m) => m.slug === mood.slug) + 1) % moods.length];

  return (
    <>
      <header className="relative isolate flex min-h-[212px] flex-col justify-end overflow-hidden px-5 pb-7 pt-[calc(72px+env(safe-area-inset-top))] lg:min-h-[236px] lg:px-7 lg:pt-16">
        <Light ids={mood.top} className="absolute inset-0 -z-10" />
        <div aria-hidden className="absolute inset-0 -z-10 bg-linear-to-b from-bg/20 via-bg/55 via-50% to-bg" />
        <p className="text-[14px] font-medium text-ink/85">{mood.title}</p>
        <h1 className="mt-1.5 max-w-[25ch] text-[27px] font-semibold leading-[1.14] tracking-[-0.8px] text-balance sm:text-[30px]">{mood.ask}</h1>
        {mood.test && <p className="mt-2 max-w-[62ch] text-[14px] leading-snug text-ink-2 sm:text-[13.5px]">{mood.test}</p>}
        <div className="mt-5 flex flex-wrap items-center gap-2 sm:gap-3">
          {mood.count > 0 && <Seg label="Which films" value={seen} onChange={setSeen} options={SEEN.map((o) => ({ ...o, count: counts[o.id] }))} />}
          <div className="flex w-full gap-2 sm:w-auto sm:gap-1">
            <Act onClick={() => setAdding(true)}>Add a film</Act>
            <Act onClick={() => setEditing(true)}>Edit</Act>
            {status.read > 0 && (
              <Act onClick={() => askToRun({ kind: 'mood', mood })} disabled={status.run?.running}>
                {mood.read ? 'Compare again' : 'Find its films'}
              </Act>
            )}
          </div>
        </div>
      </header>

      <div className="px-5 pb-[calc(40px+env(safe-area-inset-bottom))] lg:px-7 lg:pb-20">
        {!detail ? (
          <BlankWall />
        ) : (
          <>
            {films.length === 0 && <p className="border-t border-line-2 py-10 text-mute">{detail.films.length === 0 ? 'No film has this mood yet.' : seen === 'yes' ? 'You haven’t seen any of these yet.' : 'You have seen all of these.'}</p>}
            {films.length > 0 && (
              <ul className={wallCls}>
                {films.map((f) => (
                  <Tile key={f.id} film={f} note={note(f)} action={off(f)} />
                ))}
              </ul>
            )}
            {missed.length > 0 && (
              <Group title="Just missed" sub="Partly this, but the films above answer it better. Closest first.">
                {missed.map((f) => (
                  <Tile key={f.id} film={f} note={note(f)} faint action={on(f, <Plus size={16} />)} />
                ))}
              </Group>
            )}
            {traces.length > 0 && (
              <Group title="Only a trace" sub={`${plural(traces.length, 'film')} that could be mistaken for this, and what is really there. They don’t count.`}>
                {traces.map((f) => (
                  <Tile key={f.id} film={f} note={note(f)} faint action={on(f, <Plus size={16} />)} />
                ))}
              </Group>
            )}
            {removed.length > 0 && (
              <Group title="You took these off">
                {removed.map((f) => (
                  <Tile key={f.id} film={f} faint action={on(f, <RotateCcw size={15} />)} />
                ))}
              </Group>
            )}
            {next && next.slug !== mood.slug && (
              <a href={href('moods', next.slug)} className="mt-14 flex h-20 items-center gap-4 border-t border-line-2 active:opacity-70 lg:hidden">
                <Frames ids={next.top} className="h-11 w-16" />
                <span className="min-w-0 flex-1">
                  <span className="block text-[13px] text-mute">Next mood</span>
                  <span className="block truncate text-[16px] font-semibold">{next.title}</span>
                </span>
                <ChevronRight size={18} className="text-mute" />
              </a>
            )}
          </>
        )}
      </div>

      {editing && <MoodEditor mood={mood} onClose={() => setEditing(false)} />}
      {adding && <Finder placeholder={`Add a film to ${mood.title}`} onClose={() => setAdding(false)} onFilm={(f) => void give(f, mood.slug)} taken={{ ids: new Set(detail?.films.map((f) => f.id)), label: 'already here' }} />}
    </>
  );
}

function Act({ onClick, disabled, children }: { onClick: () => void; disabled?: boolean; children: ReactNode }) {
  return (
    <button type="button" onClick={onClick} disabled={disabled} className="h-11 flex-1 whitespace-nowrap rounded-lg px-3 text-[14px] font-medium text-ink transition hover:bg-white/10 active:bg-white/15 disabled:opacity-45 cursor-pointer max-sm:bg-white/10 sm:h-9 sm:flex-none sm:rounded-md sm:text-[13.5px]">
      {children}
    </button>
  );
}

function Group({ title, sub, children }: { title: string; sub?: string; children: ReactNode }) {
  return (
    <section className="mt-14 border-t border-line-2 pt-6">
      <h2 className="text-[17px] font-semibold tracking-[-0.3px]">{title}</h2>
      {sub && <p className="mt-1 max-w-[64ch] leading-snug text-mute">{sub}</p>}
      <ul className={`${wallCls} mt-4`}>{children}</ul>
    </section>
  );
}
