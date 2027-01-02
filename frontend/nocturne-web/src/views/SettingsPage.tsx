import { useEffect, useRef, useState } from 'react';
import type { ReactNode } from 'react';
import { api } from '../lib/api';
import { money, plural, useApp } from '../lib/app';
import { cn } from '../lib/cn';
import { timeAgo, worklistReason } from '../lib/enrichment';
import type { CoverageStatus, EnrichmentRow, SettingsInfo, Spending, SyncStatus, Taste } from '../lib/types';
import { ApiKeyForm } from '../components/ApiKeyForm';
import { Blank } from '../components/Loading';
import { JellyfinConnectForm } from '../components/JellyfinConnectForm';
import { LinkAppPanel } from '../components/LinkAppPanel';
import { countLooks, describeLooks, useLooks } from '../components/Looks';
import { Button } from '../ui/Button';
import { Dialog } from '../ui/Dialog';
import { inputCls } from '../ui/Input';
import { Toggle } from '../ui/Toggle';

export function SettingsPage({ version }: { version: string }) {
  const { status, films, say, refresh, askToRun } = useApp();
  const [info, setInfo] = useState<SettingsInfo | null>(null);
  const [spending, setSpending] = useState<Spending | null>(null);
  const [sync, setSync] = useState<SyncStatus | null>(null);
  const [coverage, setCoverage] = useState<CoverageStatus | null>(null);
  const [connect, setConnect] = useState(false);
  const [noStory, setNoStory] = useState<EnrichmentRow[] | null>(null);
  const file = useRef<HTMLInputElement>(null);
  const run = status.run;

  const fail = (e: unknown) => say(e instanceof Error ? e.message : 'That didn’t work', 'error');
  const load = () =>
    Promise.all([api.settings.info().then(setInfo), api.settings.spending().then(setSpending), api.sync.status().then(setSync), api.enrichment.coverageStatus().then(setCoverage)]).catch(fail);
  useEffect(() => {
    void load();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  const watching = sync?.isRunning || coverage?.running;
  useEffect(() => {
    if (!watching) return;
    const t = window.setInterval(async () => {
      try {
        const [s, c] = await Promise.all([api.sync.status(), api.enrichment.coverageStatus()]);
        setSync(s);
        setCoverage(c);
        if (!s.isRunning && !c.running) {
          await Promise.all([refresh(), load()]);
          say('Up to date');
        }
      } catch {
        // asked again on the next tick
      }
    }, 1500);
    return () => window.clearInterval(t);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [watching]);

  async function saveKey(kind: 'anthropic' | 'omdb', key: string) {
    try {
      await (kind === 'anthropic' ? api.settings.saveAnthropicKey(key) : api.settings.saveOmdbKey(key));
      await load();
      say('Key saved');
    } catch (e) {
      fail(e);
    }
  }

  async function backup() {
    try {
      const blob = new Blob([JSON.stringify(await api.data.export(), null, 2)], { type: 'application/json' });
      const a = document.createElement('a');
      a.href = URL.createObjectURL(blob);
      a.download = `nocturne-${new Date().toISOString().slice(0, 10)}.json`;
      a.click();
      window.setTimeout(() => URL.revokeObjectURL(a.href), 1000);
    } catch (e) {
      fail(e);
    }
  }

  async function restore(f: File) {
    try {
      await api.data.import(JSON.parse(await f.text()));
      await refresh();
      say('Your moods and changes are back');
    } catch {
      say('That file isn’t a Nocturne backup', 'error');
    }
  }

  const facts = spending?.enrichment;
  const without = facts ? (facts.no_plot ?? 0) + (facts.unresolved ?? 0) : 0;
  const cap = spending?.monthly_budget_usd ?? 0;

  return (
    <div className="max-w-[900px] px-5 pb-28 pt-[calc(60px+env(safe-area-inset-top))] lg:px-7 lg:pt-7">
      <h1 className="text-[25px] font-semibold tracking-[-0.75px] sm:text-[30px]">Settings</h1>

      <Section title="Reading films" sub="Every film is read on its own for its moods. Then the films of each mood are held against each other, and only the ones that stand out are in it.">
        <Line title={`${status.read} of ${status.films} films read`} help={status.read > 0 ? (status.withoutMood > 0 ? `${plural(status.withoutMood, 'film')} fit no mood.` : 'Every film read so far has a mood.') : 'New films are read by themselves once this has been done.'}>
          {run?.running ? (
            <Button variant="outline" onClick={() => void api.engine.cancel().then(refresh).catch(fail)}>
              Stop at {Math.round((run.processed / Math.max(1, run.total)) * 100)}%
            </Button>
          ) : status.unfinished ? (
            <Button onClick={() => askToRun({ kind: 'resume' })}>Carry on</Button>
          ) : (
            <Button variant={status.read ? 'outline' : 'primary'} onClick={() => askToRun({ kind: 'all' })}>
              {status.read ? 'Read all again' : 'Read all films'}
            </Button>
          )}
        </Line>
        {run && !run.running && run.finishedAt && (
          <Line
            title={run.status === 'done' ? `Last finished ${timeAgo(run.finishedAt)}` : `Last stopped ${timeAgo(run.finishedAt)}`}
            help={`It cost ${money(run.costUsd)}.${run.status === 'error' ? ` ${run.error === 'budget' ? 'It reached the monthly limit.' : `What went wrong: ${run.error}`}` : ''}`}
          >
            {status.canGoBack && (
              <Button variant="outline" onClick={() => void api.engine.goBack().then(async () => { await refresh(); say('Back to how it was before'); }).catch(fail)}>
                Go back to before
              </Button>
            )}
          </Line>
        )}
        {status.own > 0 && status.read > 0 && (
          <Line title={`Agrees with you on ${status.ownAgreed} of ${status.own}`} help="You gave films these moods yourself. The AI is never told, so this shows how well it does alone. Your word always counts over its own." />
        )}
      </Section>

      <Section title="Faces and previews" sub="Every film is gone through once, to know who is on the screen and to make the small pictures for skipping. At any hour, but only while nobody is watching.">
        <Looks />
      </Section>

      <Section title="Your taste" sub="Your own ratings and reviews settle it when two films answer a mood equally well.">
        <Letterboxd />
      </Section>

      <Section title="Spending" sub="Reading films uses Claude and costs money. Everything stops at the limit.">
        <Line title={`${money(spending?.budget_spent_usd ?? status.spent)} this month`} help={cap ? `Of ${money(cap)}.` : 'No limit set.'} below={cap > 0 && <Bar limit part={(spending?.budget_spent_usd ?? 0) / cap} />}>
          {spending && <Limit value={cap} onSave={(v) => api.settings.saveSpending({ monthly_budget_usd: v }).then(async (s) => { setSpending(s); await refresh(); say('Limit saved'); }).catch(fail)} />}
        </Line>
      </Section>

      <Section title="Library" sub="Films come from Jellyfin. What happens in them comes from Wikipedia.">
        <Line title={plural(films.length, 'film')} help={sync?.isRunning ? `Looking… ${sync.moviesFound} found` : sync?.lastSyncAt ? `Last checked ${timeAgo(sync.lastSyncAt)}. New films also arrive by themselves.` : 'New films arrive by themselves.'}>
          <Button variant="outline" disabled={sync?.isRunning} onClick={() => { api.sync.trigger(); setSync((s) => (s ? { ...s, isRunning: true } : s)); }}>
            {sync?.isRunning ? 'Checking…' : 'Check now'}
          </Button>
        </Line>
        <Line
          title={without > 0 ? `${plural(without, 'film')} without a story` : 'Every film’s story is known'}
          help={coverage?.running ? `Looking up stories, ${coverage.processed} of ${coverage.total}` : without > 0 ? 'Wikipedia doesn’t have them, so they are read from their Jellyfin description only.' : 'From Wikipedia, or looked up on the web.'}
          below={
            without > 0 && (
              <button type="button" className="-my-3 h-11 text-[13.5px] font-medium underline underline-offset-4 cursor-pointer" onClick={() => (noStory ? setNoStory(null) : void Promise.all([api.enrichment.worklist('no_plot'), api.enrichment.worklist('unresolved')]).then(([a, b]) => setNoStory([...a.items, ...b.items])).catch(fail))}>
                {noStory ? 'Hide them' : 'Which ones?'}
              </button>
            )
          }
        >
          <Button variant="outline" disabled={coverage?.running} onClick={() => void api.enrichment.coverageStart().then(setCoverage).catch(fail)}>
            {coverage?.running ? 'Looking…' : 'Look up missing'}
          </Button>
        </Line>
        {noStory && <NoStory rows={noStory} />}
        <Line title="Search the web for the rest" help="Lets the AI look up a film that has no story on Wikipedia, for about $0.05 to $0.10 each.">
          <Toggle label="Search the web for missing stories" active={!!spending?.model_fallback} onChange={(on) => void api.settings.saveSpending({ model_fallback: on }).then(setSpending).catch(fail)} />
        </Line>
      </Section>

      <Section title="Connections">
        <Line title="Jellyfin" help={info?.jellyfin_url || 'Not connected'}>
          <Button variant="outline" onClick={() => setConnect((v) => !v)}>
            {connect ? 'Close' : 'Change'}
          </Button>
        </Line>
        {connect && (
          <div className="rounded-lg bg-canvas p-5">
            <JellyfinConnectForm loadExisting onConnected={() => void load()} />
          </div>
        )}
        <div className="space-y-5 pt-1">
          <ApiKeyForm label="Anthropic key" placeholder="sk-ant-…" helpText="Needed to read films." isSet={!!info?.anthropic_key_set} onSave={(k) => saveKey('anthropic', k)} />
          <ApiKeyForm label="OMDb key" placeholder="Key" helpText="Optional. Adds ratings to the app and awards to what is known of a film." isSet={!!info?.omdb_key_set} onSave={(k) => saveKey('omdb', k)} />
        </div>
      </Section>

      <Section title="The Nocturne app" sub="Scan this with your phone to connect the app to this server.">
        <LinkAppPanel />
      </Section>

      <Section title="Backup" sub="One file with your moods and every change you made to a film.">
        <div className="flex flex-wrap gap-2">
          <Button variant="outline" onClick={() => void backup()}>
            Save a backup
          </Button>
          <Button variant="ghost" onClick={() => file.current?.click()}>
            Bring one back
          </Button>
          <input
            ref={file}
            type="file"
            accept="application/json"
            hidden
            onChange={(e) => {
              const f = e.target.files?.[0];
              e.target.value = '';
              if (f) void restore(f);
            }}
          />
        </div>
      </Section>
      <p className="mt-12 text-[13px] text-faint">NocturneServer {version}</p>
    </div>
  );
}

function Section({ title, sub, children }: { title: string; sub?: string; children: ReactNode }) {
  return (
    <section className="mt-8 grid gap-x-10 gap-y-5 border-t border-line pt-6 md:grid-cols-[220px_minmax(0,1fr)]">
      <div>
        <h2 className="text-[15px] font-semibold">{title}</h2>
        {sub && <p className="mt-1.5 leading-[1.5] text-mute">{sub}</p>}
      </div>
      <div className="min-w-0 space-y-6">{children}</div>
    </section>
  );
}

function Line({ title, help, children, below }: { title: string; help?: string; children?: ReactNode; below?: ReactNode }) {
  return (
    <div>
      <div className="flex items-start justify-between gap-x-5 gap-y-3 max-sm:has-[form]:flex-wrap">
        <div className="min-w-0">
          <div className="text-[14px] font-medium">{title}</div>
          {help && <p className="mt-0.5 leading-snug text-mute [overflow-wrap:anywhere]">{help}</p>}
        </div>
        {children && <div className="shrink-0 max-sm:has-[form]:w-full">{children}</div>}
      </div>
      {below && <div className="mt-3">{below}</div>}
    </div>
  );
}

function Looks() {
  const { films } = useApp();
  const looks = useLooks(4);
  if (!looks) return <Blank className="h-24 w-full" />;
  const now = describeLooks(looks, films);
  const { people, previews, total } = looks.films;
  return (
    <>
      <div role="status">
        <Line title={now.title} help={now.help} />
      </div>
      {looks.isLearning && (
        <>
          <Line title={`Who is on the screen: ${people.ready} of ${plural(total, 'film')}`} help={countLooks(looks.films, looks.episodes, 'people')} below={<Bar part={people.ready / Math.max(1, total)} />} />
          <Line title={`Small pictures: ${previews.ready} of ${plural(total, 'film')}`} help={countLooks(looks.films, looks.episodes, 'previews')} below={<Bar part={previews.ready / Math.max(1, total)} />} />
        </>
      )}
    </>
  );
}

// `limit`: reaching the end is bad news.
function Bar({ part, limit }: { part: number; limit?: boolean }) {
  return (
    <span aria-hidden className="block h-2 overflow-hidden rounded-sm bg-canvas-2">
      <i className={cn('block h-full rounded-sm', limit && part >= 0.95 ? 'bg-bad' : 'bg-ink')} style={{ width: `${Math.min(100, part * 100)}%` }} />
    </span>
  );
}

function Limit({ value, onSave }: { value: number; onSave: (v: number) => void }) {
  const [text, setText] = useState(String(value));
  const next = Number(text);
  const valid = text.trim() !== '' && Number.isFinite(next) && next >= 0;
  return (
    <form
      className="flex items-center gap-2"
      onSubmit={(e) => {
        e.preventDefault();
        if (valid && next !== value) onSave(next);
      }}
    >
      <label className="flex items-center gap-1.5 text-[14px] text-mute">
        $<input inputMode="decimal" aria-label="Monthly limit in dollars" value={text} onChange={(e) => setText(e.target.value)} className={cn(inputCls, 'max-w-24 sm:max-w-20')} />
      </label>
      <Button type="submit" variant="outline" disabled={!valid || next === value}>
        Save limit
      </Button>
    </form>
  );
}

// The owner's taste in their own ratings, not in a sentence about themselves.
function Letterboxd() {
  const { say } = useApp();
  const [taste, setTaste] = useState<Taste | null>(null);
  const [name, setName] = useState('');
  const [busy, setBusy] = useState(false);
  const [editing, setEditing] = useState(false);
  useEffect(() => void api.engine.taste().then(setTaste).catch(() => undefined), []);
  if (!taste) return <Blank className="h-24 w-full" />;

  const follow = async (who: string) => {
    setBusy(true);
    try {
      const t = await api.engine.follow(who);
      setTaste(t);
      setEditing(false);
      setName('');
      say(t.letterboxd ? 'Your ratings are here' : 'Letterboxd is off');
    } catch (e) {
      say(e instanceof Error ? e.message : 'That didn’t work', 'error');
    }
    setBusy(false);
  };

  if (!taste.letterboxd || editing)
    return (
      <form
        onSubmit={(e) => {
          e.preventDefault();
          if (name.trim()) void follow(name);
        }}
      >
        <label htmlFor="letterboxd" className="text-[14px] font-medium">
          Your Letterboxd name
        </label>
        <div className="mt-2 flex max-w-[420px] gap-2">
          <input id="letterboxd" value={name} onChange={(e) => setName(e.target.value)} placeholder="name, or a link to your profile" autoCapitalize="none" autoCorrect="off" spellCheck={false} className={inputCls} />
          <Button type="submit" disabled={busy || !name.trim()}>
            {busy ? 'Looking…' : 'Use it'}
          </Button>
        </div>
        {editing && (
          <div className="mt-2 flex gap-1">
            <Button variant="ghost" size="sm" onClick={() => setEditing(false)}>
              Keep {taste.letterboxd}
            </Button>
            <Button variant="ghost" size="sm" onClick={() => void follow('')} disabled={busy}>
              Stop using Letterboxd
            </Button>
          </div>
        )}
      </form>
    );
  return (
    <div>
      <Line title={`letterboxd.com/${taste.letterboxd}`} help={[plural(taste.films.length, 'film'), taste.lists.length > 0 && plural(taste.lists.length, 'list'), taste.checkedAt && `checked ${timeAgo(taste.checkedAt)}`].filter(Boolean).join(', ')}>
        <Button variant="outline" onClick={() => setEditing(true)}>
          Change
        </Button>
      </Line>
      <ul className="mt-4 divide-y divide-line-2/70 border-y border-line-2/70">
        {taste.films.slice(0, 6).map((f, i) => (
          <li key={`${f.title}${i}`} className="flex items-baseline justify-between gap-4 py-2.5">
            <span className="min-w-0 truncate text-[14px]">{f.title}</span>
            {f.rating != null && (
              <span className="shrink-0 tracking-[1px] text-ink-2" role="img" aria-label={`${f.rating} of 5`}>
                {'★'.repeat(Math.floor(f.rating))}
                {f.rating % 1 > 0 && '½'}
              </span>
            )}
          </li>
        ))}
      </ul>
      <p className="mt-3 leading-snug text-mute">Letterboxd only shares the latest ones, so this grows as you rate more.</p>
    </div>
  );
}

function NoStory({ rows }: { rows: EnrichmentRow[] }) {
  const { films, openFilm } = useApp();
  return (
    <ul className="max-h-[320px] overflow-y-auto rounded-lg bg-canvas px-4 py-1">
      {rows.map((r) => (
        <li key={r.jellyfinId} className="border-b border-line-2/60 last:border-b-0">
          <button type="button" onClick={() => openFilm(r.jellyfinId)} className="flex w-full items-baseline justify-between gap-4 py-2.5 text-left cursor-pointer">
            <span className="text-[14px] font-medium">{films.find((f) => f.id === r.jellyfinId)?.title ?? 'Untitled'}</span>
            <span className="shrink-0 text-[12.5px] text-mute">{worklistReason(r)}</span>
          </button>
        </li>
      ))}
    </ul>
  );
}

// Says what a run does and costs before anything is spent.
export function RunDialog({ onClose, onGo, title, children, go, tooMuch }: { onClose: () => void; onGo: () => Promise<void>; title: string; children: ReactNode; go: string; tooMuch?: string }) {
  const [busy, setBusy] = useState(false);
  return (
    <Dialog
      open
      onClose={onClose}
      size="sm"
      title={title}
      actions={
        <>
          <Button variant="ghost" onClick={onClose}>
            Not now
          </Button>
          <Button
            disabled={busy}
            onClick={async () => {
              setBusy(true);
              await onGo();
              setBusy(false);
            }}
          >
            {go}
          </Button>
        </>
      }
    >
      <div className="space-y-3 text-[14.5px] leading-[1.5] text-ink-2">
        {children}
        {tooMuch && <p className="text-bad">{tooMuch}</p>}
      </div>
    </Dialog>
  );
}
