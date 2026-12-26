import { cn } from '../lib/cn';

interface ToggleProps {
  active: boolean;
  disabled?: boolean;
  onChange: (next: boolean) => void;
  label?: string;
}

// A round switch: ink track when on, white thumb.
export function Toggle({ active, disabled, onChange, label }: ToggleProps) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={active}
      aria-label={label}
      disabled={disabled}
      onClick={() => onChange(!active)}
      className={cn(
        // A finger gets more room than the switch takes.
        'relative inline-flex before:absolute before:-inset-x-2 before:-inset-y-3 h-5 w-9 shrink-0 items-center rounded-full transition-colors cursor-pointer',
        active ? 'bg-ink' : 'bg-line-2',
        disabled && 'opacity-40 cursor-not-allowed',
      )}
    >
      <span
        className={cn(
          'absolute left-[2px] top-[2px] h-4 w-4 rounded-full shadow-[0_1px_2px_rgba(0,0,0,.25)] transition-transform',
          active ? 'translate-x-4 bg-on-ink' : 'translate-x-0 bg-ink-2',
        )}
      />
    </button>
  );
}
