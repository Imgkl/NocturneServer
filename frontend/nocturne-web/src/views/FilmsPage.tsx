import { useMemo, useState } from 'react';
import { Search } from 'lucide-react';
import { fold, useApp } from '../lib/app';
import type { Film } from '../lib/types';
import { cn } from '../lib/cn';
import { FILM_LISTS, SEEN, type Seen, seenTest } from '../lib/lists';
import { href } from '../lib/route';
import { Tile, useArrows, wallCls } from '../components/Wall';
import { Seg } from '../ui/Seg';

// All films, or the ones worth a second look, each with its moods under it.
export function FilmsPage({ list }: { list: string }) {
  const { films, moods } = useApp();
  const [q, setQ] = useState('');
  const [seen, setSeen] = useState<Seen>('all');
  useArrows();
  const view = FILM_LISTS.find((l) => l.id === list) ?? FILM_LISTS[0];
  const shown = useMemo(() => {
    const s = fold(q.trim());
    return films.filter((f) => view.test(f) && (!s || fold(f.title).includes(s)) && seenTest(seen)(f));
  }, [films, view, q, seen]);
  const titles = useMemo(() => new Map(moods.map((m) => [m.slug, m.title])), [moods]);

  return (
    <div className="px-5 pb-20 pt-[calc(60px+env(safe-area-inset-top))] lg:px-7 lg:pt-7">
      <h1 className="text-[25px] font-semibold tracking-[-0.75px] sm:text-[30px]">Films</h1>
      <nav aria-label="Which films" className="pane -mx-5 mt-4 flex gap-6 overflow-x-auto border-b border-line px-5 lg:mx-0 lg:px-0">
        {FILM_LISTS.map((l) => (
          <a key={l.id} href={href('films', l.id)} aria-current={l === view ? 'page' : undefined} className={cn('-mb-px flex h-11 shrink-0 items-center gap-1.5 border-b-2 text-[14px] font-medium', l === view ? 'border-ink' : 'border-transparent text-mute hover:text-ink')}>
            {l.label} <span className="font-normal tabular-nums text-faint">{films.filter(l.test).length}</span>
          </a>
        ))}
      </nav>
      <div className="mb-6 mt-4 flex flex-wrap items-center gap-3">
        <label className="flex h-11 w-full items-center gap-2.5 rounded-lg sm:h-9 bg-canvas px-3 focus-within:ring-2 focus-within:ring-ink sm:w-72">
          <Search size={15} className="shrink-0 text-mute" />
          <input value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search by title" aria-label="Search films" className="h-full w-full bg-transparent text-[16px] outline-none placeholder:text-mute sm:text-[13.5px]" />
        </label>
        <Seg label="Which films" value={seen} onChange={setSeen} options={SEEN} />
      </div>
      {shown.length === 0 && <p className="py-6 text-mute">{q || seen !== 'all' ? 'No film matches that.' : view.empty}</p>}
      <ul className={wallCls}>
        {shown.map((f) => (
          <Tile key={f.id} film={f} note={f.moods.length > 0 ? <Moods film={f} titles={titles} /> : f.read ? 'Fits no mood' : 'Not read yet'} />
        ))}
      </ul>
    </div>
  );
}

// What it mostly is stands out from what it partly is.
function Moods({ film, titles }: { film: Film; titles: Map<string, string> }) {
  return film.moods.map((m, i) => (
    <span key={m.slug} className={m.strength === 'core' ? 'text-ink-2' : 'text-faint'}>
      {titles.get(m.slug) ?? m.slug}
      {i < film.moods.length - 1 && ', '}
    </span>
  ));
}
