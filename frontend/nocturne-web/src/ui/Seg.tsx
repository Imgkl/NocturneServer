import { cn } from '../lib/cn';

interface SegProps<T extends string> {
  value: T;
  options: { id: T; label: string; count?: number }[];
  onChange: (v: T) => void;
  label: string;
}

// Pick one of a few.
export function Seg<T extends string>({ value, options, onChange, label }: SegProps<T>) {
  return (
    <div role="radiogroup" aria-label={label} className="flex w-full rounded-lg bg-white/10 p-[3px] sm:w-auto">
      {options.map((o) => (
        <button
          key={o.id}
          type="button"
          role="radio"
          aria-checked={o.id === value}
          onClick={() => onChange(o.id)}
          className={cn('h-10 flex-1 whitespace-nowrap rounded-md px-3 text-[14px] transition-colors sm:h-[30px] sm:text-[13px] sm:pointer-coarse:h-10 cursor-pointer', o.id === value ? 'bg-ink font-semibold text-on-ink' : 'font-medium text-ink-2 hover:text-ink')}
        >
          {o.label}
          {o.count != null && <span className={cn('ml-1.5 font-normal tabular-nums', o.id === value ? 'opacity-60' : 'opacity-65')}>{o.count}</span>}
        </button>
      ))}
    </div>
  );
}
