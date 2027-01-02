import { useState } from 'react';
import type { ReactNode } from 'react';
import { Plus, Search, Settings } from 'lucide-react';
import { money, plural, useApp } from '../lib/app';
import { cn } from '../lib/cn';
import { href, type Route } from '../lib/route';
import { Button } from '../ui/Button';
import { useLooksFoot } from './Looks';
import { MoodEditor } from './MoodEditor';
import { Wordmark } from './Logo';
import { Frames, Poster } from './Poster';

// Every list there is. On a phone this is the first page.
export function Side({ route, onSearch }: { route: Route; onSearch: () => void }) {
  const { moods, films, wide } = useApp();
  const [adding, setAdding] = useState(false);
  const mood = route.page === 'moods' ? route.arg || moods[0]?.slug : '';
  const picked = wide || !!route.arg;
  return (
    <div className="flex min-h-dvh flex-col pt-[env(safe-area-inset-top)] lg:h-dvh lg:min-h-0">
      <div className="flex h-14 shrink-0 items-center gap-0.5 pl-5 pr-2.5 max-lg:-order-2 lg:h-[60px] max-lg:sticky max-lg:top-0 max-lg:z-20 max-lg:bg-bg/90 max-lg:backdrop-blur-lg">
        <a href="#moods" className="mr-auto">
          <Wordmark />
        </a>
        <button type="button" onClick={onSearch} aria-label="Find a film or mood" title="Find a film or mood ( / )" className="grid h-11 w-11 place-items-center rounded-md text-mute lg:h-9 lg:w-9 hover:bg-canvas hover:text-ink cursor-pointer">
          <Search className="h-[19px] w-[19px] lg:h-4 lg:w-4" />
        </button>
        <a href="#settings" aria-label="Settings" title="Settings" aria-current={route.page === 'settings' ? 'page' : undefined} className={cn('grid h-11 w-11 place-items-center lg:h-9 lg:w-9 rounded-md hover:bg-canvas hover:text-ink', route.page === 'settings' ? 'bg-canvas text-ink' : 'text-mute')}>
          <Settings className="h-[19px] w-[19px] lg:h-4 lg:w-4" />
        </a>
      </div>
      <div className="pane min-h-0 flex-1 px-2.5 pb-[calc(24px+env(safe-area-inset-bottom))] lg:overflow-y-auto lg:pb-4">
        <Row href="#films" on={route.page === 'films'} count={films.length}>
          <span className="max-lg:text-[17px] max-lg:font-semibold max-lg:tracking-[-0.3px]">All films</span>
        </Row>
        <nav aria-label="Moods" className="border-line lg:mt-2 lg:border-t lg:pt-2">
          {moods.map((m) => (
            <Row key={m.slug} href={href('moods', m.slug)} on={picked && mood === m.slug} count={m.count} posters={m.top}>
              <Frames ids={m.top} className={cn('h-[23px] w-[34px] max-lg:hidden', mood !== m.slug && 'opacity-75')} />
              <span className="min-w-0 leading-[1.15]">
                <span className="block max-lg:text-[17px] max-lg:font-semibold max-lg:tracking-[-0.3px]">{m.title}</span>
                <span className="mt-1.5 block text-[13px] text-mute lg:hidden">{m.count === 0 ? 'No films yet' : `${plural(m.count, 'film')}, ${m.unseen === 0 ? 'all seen' : `${m.unseen} not seen`}`}</span>
              </span>
            </Row>
          ))}
          <button type="button" onClick={() => setAdding(true)} className="flex h-16 w-full items-center gap-2.5 rounded-md px-2.5 text-[15px] text-mute hover:text-ink cursor-pointer lg:h-8 lg:text-[13.5px]">
            <span className="grid place-items-center lg:w-[34px]">
              <Plus size={15} />
            </span>
            Add a mood
          </button>
        </nav>
      </div>
      <Engine />
      {adding && <MoodEditor onClose={() => setAdding(false)} />}
    </div>
  );
}

function Row({ href, on, count, posters, children }: { href: string; on: boolean; count: number; posters?: string[]; children: ReactNode }) {
  return (
    <a href={href} aria-current={on ? 'page' : undefined} className={cn('flex items-center gap-2.5 px-2.5 text-[15px] transition-colors active:bg-surface max-lg:border-b max-lg:border-line lg:h-8 lg:rounded-md lg:text-[13.5px]', posters ? 'h-[92px]' : 'h-16', on ? 'bg-canvas font-medium text-ink' : 'text-ink-2 hover:bg-surface hover:text-ink')}>
      {children}
      <span className={cn('ml-auto pl-2 text-[13px] font-normal tabular-nums text-faint', posters && 'max-lg:hidden')}>{count}</span>
      {posters && (
        <span aria-hidden className="ml-auto flex shrink-0 gap-1 lg:hidden">
          {posters.slice(0, 3).map((id) => (
            <Poster key={id} id={id} className="h-[66px] w-11 rounded-[4px]" />
          ))}
        </span>
      )}
    </a>
  );
}

// Only there while something goes on or needs the owner.
function Engine() {
  const { status, askToRun } = useApp();
  const looks = useLooksFoot();
  const run = status.run;
  const waiting = status.films - status.read;
  if (status.films === 0) return null;
  if (run?.running) {
    const part = run.total ? run.processed / run.total : 0;
    // Only comparing is quick; a new mood has every film read for it first.
    const quick = !!run.moods && run.total <= run.moods.length;
    return (
      <Foot title={quick ? 'Comparing the films again' : 'Reading your films'} text={quick ? 'This takes a minute or two.' : `${Math.round(part * 100)}% done. You can close this page.`}>
        {!quick && <Thin part={part} />}
      </Foot>
    );
  }
  if (status.unfinished)
    return (
      <Foot title="The reading stopped early" text={run?.error === 'budget' ? 'It reached this month’s limit.' : 'What it did so far is kept.'}>
        <Button className="mt-3 w-full" onClick={() => askToRun({ kind: 'resume' })}>
          Carry on
        </Button>
      </Foot>
    );
  if (waiting > Math.max(5, status.films / 20))
    return (
      <Foot title={waiting === status.films ? 'No film has been read yet' : `${plural(waiting, 'film')} to read`} text="Until then these lists are a first draft.">
        <Button className="mt-3 w-full" onClick={() => askToRun({ kind: 'all' })}>
          Read all, about {money(status.fullCost)}
        </Button>
      </Foot>
    );
  if (looks)
    return (
      <a href="#settings" className="block hover:bg-surface">
        <Foot title={looks.title} text={looks.text}>
          <Thin part={looks.part} />
        </Foot>
      </a>
    );
  return null;
}

function Thin({ part }: { part: number }) {
  return (
    <span aria-hidden className="mt-3 block h-1 overflow-hidden rounded-sm bg-canvas-2">
      <i className="block h-full bg-ink transition-[width] duration-700" style={{ width: `${Math.max(2, part * 100)}%` }} />
    </span>
  );
}

function Foot({ title, text, children }: { title: string; text: string; children?: ReactNode }) {
  return (
    <div className="shrink-0 border-t border-line px-5 pb-5 pt-4 max-lg:-order-1 max-lg:border-b max-lg:border-t-0 max-lg:pt-0">
      <p className="font-medium">{title}</p>
      <p className="mt-0.5 text-[13px] text-mute">{text}</p>
      {children}
    </div>
  );
}
