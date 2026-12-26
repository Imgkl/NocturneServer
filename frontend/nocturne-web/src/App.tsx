import { useCallback, useEffect, useRef, useState } from 'react';
import type { SetStateAction } from 'react';
import { api, fetchVersion } from './lib/api';
import { AppContext, money, useWide, type AppState, type RunRequest } from './lib/app';
import { cn } from './lib/cn';
import { go, useRoute } from './lib/route';
import type { Film, Mood, MoodStatus } from './lib/types';
import { FilmPanel } from './components/FilmPanel';
import { Finder } from './components/Finder';
import { BlankPage } from './components/Loading';
import { Side } from './components/Side';
import { TopBar } from './components/TopBar';
import { FilmsPage } from './views/FilmsPage';
import { MoodPage } from './views/MoodsPage';
import { RunDialog, SettingsPage } from './views/SettingsPage';
import { OnboardingView } from './views/onboarding/OnboardingView';
import { Button } from './ui/Button';
import { Toast, useToast } from './ui/Toast';

// The film this step of the browser's history shows.
const held = (): string | null => (history.state as { film?: string } | null)?.film ?? null;

type Data = { moods: Mood[]; films: Film[]; status: MoodStatus };

export default function App() {
  const route = useRoute();
  const wide = useWide();
  const { toast, say } = useToast();
  const [ready, setReady] = useState<'loading' | 'new' | 'yes' | 'down'>('loading');
  const [data, setData] = useState<Data | null>(null);
  const [revision, setRevision] = useState(0);
  const [version, setVersion] = useState('');
  const [film, setFilm] = useState<string | null>(() => (wide ? null : held()));
  const [finding, setFinding] = useState(false);
  const [asking, setAsking] = useState<RunRequest | null>(null);

  const refresh = useCallback(async () => {
    const [moods, { films }, status] = await Promise.all([api.moods.list(), api.films.list(), api.engine.status()]);
    setData({ moods, films, status });
    setRevision((n) => n + 1);
  }, []);

  const start = useCallback(async () => {
    try {
      if (!(await api.onboarding.status()).configured) return setReady('new');
      await refresh();
      setReady('yes');
      setVersion((await fetchVersion()) ?? '');
    } catch {
      setReady('down');
    }
  }, [refresh]);
  useEffect(() => void start(), [start]);

  // While films are being read, follow along and show what is new every so often.
  const running = data?.status.run?.running ?? false;
  const ticks = useRef(0);
  useEffect(() => {
    if (!running) return;
    const t = window.setInterval(async () => {
      try {
        const status = await api.engine.status();
        ticks.current += 1;
        if (!status.run?.running) {
          await refresh();
          if (status.run?.status === 'done') say(status.run.moods ? 'Its films are ready' : 'Every film has been read');
          else if (status.run?.status === 'error') say(status.run.error === 'budget' ? 'Stopped at this month’s spending limit' : 'The reading stopped early. What it did so far is kept.', 'error');
        } else if (ticks.current % 5 === 0) await refresh();
        else setData((d) => d && { ...d, status });
      } catch {
        // asked again on the next tick
      }
    }, 3000);
    return () => window.clearInterval(t);
  }, [running, refresh, say]);

  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      const el = e.target as HTMLElement;
      if (/^(INPUT|TEXTAREA|SELECT)$/.test(el?.tagName) || document.querySelector('[aria-modal="true"]')) return;
      if (e.key === '/' || ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k')) {
        e.preventDefault();
        setFinding(true);
      }
    };
    window.addEventListener('keydown', key);
    return () => window.removeEventListener('keydown', key);
  }, []);
  // Beside the page a film stays open. Over it, on a phone, it is a step of its own: the back
  // button closes it, and coming back from one of its moods opens it again.
  const openFilm = useCallback(
    (what: SetStateAction<string | null>) => {
      if (wide) return setFilm(what);
      const id = typeof what === 'function' ? what(held()) : what;
      if (!id) return held() ? history.back() : setFilm(null);
      if (held()) history.replaceState({ film: id }, '');
      else history.pushState({ film: id }, '');
      setFilm(id);
    },
    [wide],
  );
  const closeFilm = useCallback(() => openFilm(null), [openFilm]);
  useEffect(() => {
    const f = () => {
      setFinding(false);
      if (!wide) setFilm(held());
    };
    window.addEventListener('popstate', f);
    return () => window.removeEventListener('popstate', f);
  }, [wide]);
  useEffect(() => {
    if (!wide) setFilm(held());
    else if (route.page === 'settings') setFilm(null);
  }, [wide, route.page]);

  if (ready === 'new') return <OnboardingView onFinished={() => void start()} />;
  if (ready === 'down')
    return (
      <div className="grid min-h-dvh place-items-center px-6 text-center">
        <div>
          <p className="text-[16px] font-medium">Nocturne isn’t answering.</p>
          <Button className="mt-5" onClick={() => { setReady('loading'); void start(); }}>
            Try again
          </Button>
        </div>
      </div>
    );
  if (!data) return <BlankPage home={route.page === 'moods' && !route.arg} />;

  const { moods, films, status } = data;
  // On a phone the lists are a page of their own.
  const home = route.page === 'moods' && !route.arg;
  const mood = moods.find((m) => m.slug === route.arg) ?? moods[0];
  const name = (slug: string) => moods.find((m) => m.slug === slug)?.title ?? slug;
  // Each correction can be taken back from the message that confirms it.
  const change = (has: boolean): AppState['give'] => async (f, slug) => {
    const [act, undo] = has ? [api.films.give, api.films.take] : [api.films.take, api.films.give];
    try {
      await act(f.id, slug);
      await refresh();
      say(has ? `${f.title} is in ${name(slug)}` : `${f.title} is out of ${name(slug)} for good`, 'ok', {
        label: 'Undo',
        run: () => void undo(f.id, slug).then(refresh).then(() => say('Undone')).catch(() => say('That could not be undone', 'error')),
      });
    } catch (e) {
      say(e instanceof Error ? e.message : 'That could not be saved', 'error');
    }
  };

  async function run() {
    if (!asking) return;
    try {
      await api.engine.run(asking.kind === 'mood' ? { moods: [asking.mood.slug] } : { resume: asking.kind === 'resume' });
      setAsking(null);
      setData((d) => d && { ...d });
      await refresh();
    } catch (e) {
      say(e instanceof Error ? e.message : 'It could not start', 'error');
    }
  }

  const cost = asking?.kind !== 'mood' ? status.fullCost : asking.mood.read ? status.oneCost : status.newCost;
  const left = status.budget != null ? Math.max(0, status.budget - status.spent) : Infinity;
  const app: AppState = { moods, films, status, say, film, openFilm, wide, refresh, give: change(true), take: change(false), askToRun: setAsking, revision };

  return (
    <AppContext.Provider value={app}>
      <div className={cn('lg:grid lg:h-dvh', film && wide ? 'lg:grid-cols-[264px_minmax(0,1fr)_340px]' : 'lg:grid-cols-[264px_minmax(0,1fr)]')}>
        <div className={cn('border-line lg:border-r', !home && 'max-lg:hidden')}>
          <Side route={route} onSearch={() => setFinding(true)} />
        </div>
        <main key={route.page === 'moods' ? mood?.slug : route.page} className={cn('pane relative min-w-0 lg:h-dvh lg:overflow-y-auto', home && 'max-lg:hidden')}>
          {!home && <TopBar title={route.page === 'moods' ? (mood?.title ?? '') : route.page === 'films' ? 'Films' : 'Settings'} clear={route.page === 'moods'} onSearch={() => setFinding(true)} />}
          {route.page === 'moods' && mood && <MoodPage key={mood.slug} mood={mood} />}
          {route.page === 'films' && <FilmsPage list={route.arg} />}
          {route.page === 'settings' && <SettingsPage version={version} />}
        </main>
        {film && wide && <FilmPanel id={film} onClose={closeFilm} />}
      </div>
      {film && !wide && <FilmPanel id={film} onClose={closeFilm} />}
      {finding && <Finder placeholder="Find a film or mood" onClose={() => setFinding(false)} onFilm={(f) => openFilm(f.id)} onMood={(m) => go('moods', m.slug)} />}
      {asking && (
        <RunDialog
          onClose={() => setAsking(null)}
          onGo={run}
          title={asking.kind === 'mood' ? asking.mood.read ? `Compare ${asking.mood.title} again?` : `Find the films for ${asking.mood.title}?` : asking.kind === 'resume' ? 'Carry on reading?' : 'Read all films?'}
          go={asking.kind === 'mood' ? `Go, about ${money(cost)}` : asking.kind === 'resume' ? 'Carry on' : `Go, about ${money(cost)}`}
          tooMuch={asking.kind !== 'resume' && cost > left ? `Only ${money(left)} is left this month. It will stop there, and you can carry on later or raise the limit in Settings.` : undefined}
        >
          {asking.kind === 'mood' ? (
            <p>{asking.mood.read ? 'Every film in your library is compared for this one mood.' : `All ${films.length} films are read for this mood, then compared with each other. Your other moods stay as they are.`} Films you added or took off stay that way.</p>
          ) : asking.kind === 'resume' ? (
            <p>It starts where it stopped, so nothing is paid for twice. A whole reading is about {money(cost)}.</p>
          ) : (
            <p>All {films.length} films get their moods, then each mood is lined up. Films you added or took off stay that way, and you can go back to how it was.</p>
          )}
        </RunDialog>
      )}
      <Toast toast={toast} />
    </AppContext.Provider>
  );
}
