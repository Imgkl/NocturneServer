import { useState } from 'react';
import { api } from '../lib/api';
import { useApp } from '../lib/app';
import { go } from '../lib/route';
import type { Mood } from '../lib/types';
import { Button } from '../ui/Button';
import { Dialog } from '../ui/Dialog';
import { Field, inputCls } from '../ui/Input';

const areaCls = inputCls.replace('h-11', 'min-h-[84px] resize-y py-2.5 leading-snug').replace('sm:h-9', '');

// Write a new mood, or reword one. The sentence is what the AI goes by.
export function MoodEditor({ mood, onClose }: { mood?: Mood; onClose: () => void }) {
  const { refresh, say, askToRun } = useApp();
  const [title, setTitle] = useState(mood?.title ?? '');
  const [ask, setAsk] = useState(mood?.ask ?? '');
  const [test, setTest] = useState(mood?.test ?? '');
  const [busy, setBusy] = useState(false);
  const [removing, setRemoving] = useState(false);

  async function save() {
    setBusy(true);
    try {
      const body = { title, ask, test };
      const saved = mood ? await api.moods.save(mood.slug, body) : await api.moods.add(body);
      await refresh();
      onClose();
      if (!mood) go('moods', saved.slug);
      if (!mood || saved.ask !== mood.ask || saved.test !== mood.test) askToRun({ kind: 'mood', mood: saved });
      else say('Saved');
    } catch (e) {
      say(e instanceof Error ? e.message : 'That could not be saved', 'error');
      setBusy(false);
    }
  }

  async function remove() {
    if (!mood) return;
    setBusy(true);
    try {
      await api.moods.remove(mood.slug);
      onClose();
      go('moods');
      await refresh();
      say(`${mood.title} is gone`);
    } catch (e) {
      say(e instanceof Error ? e.message : 'That could not be removed', 'error');
      setBusy(false);
    }
  }

  if (removing && mood)
    return (
      <Dialog
        open
        onClose={onClose}
        size="sm"
        title={`Remove ${mood.title}?`}
        sub={`${mood.count} films lose this mood, along with anything you changed in it. This can’t be undone.`}
        actions={
          <>
            <Button variant="ghost" onClick={() => setRemoving(false)}>
              Keep it
            </Button>
            <Button variant="danger" onClick={() => void remove()} disabled={busy}>
              Remove
            </Button>
          </>
        }
      >
        {null}
      </Dialog>
    );

  return (
    <Dialog
      open
      onClose={onClose}
      title={mood ? 'Edit mood' : 'New mood'}
      actions={
        <>
          {mood && (
            <Button variant="ghost" className="mr-auto text-bad" onClick={() => setRemoving(true)}>
              Remove
            </Button>
          )}
          <Button onClick={() => void save()} disabled={busy || !title.trim() || !ask.trim()}>
            {busy ? 'Saving…' : 'Save'}
          </Button>
        </>
      }
    >
      <div className="space-y-5 pt-2">
        <Field label="Name">
          <input className={inputCls} value={title} onChange={(e) => setTitle(e.target.value)} placeholder="Can’t Switch Off" maxLength={60} />
        </Field>
        <Field label="What would you say when you’re in this mood?" hint="Say it the way you’d ask a friend. Films are chosen by this sentence.">
          <textarea className={areaCls} value={ask} onChange={(e) => setAsk(e.target.value)} placeholder="Something that grips me from the first minute and doesn’t let go." maxLength={300} />
        </Field>
        <Field label="What isn’t enough? (optional)" hint="For a mood that lets the wrong films in.">
          <textarea className={areaCls} value={test} onChange={(e) => setTest(e.target.value)} placeholder="One tense chase is not enough." maxLength={300} />
        </Field>
      </div>
    </Dialog>
  );
}
