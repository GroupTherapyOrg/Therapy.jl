import { createSignal } from 'solid-js';

export default function Counter() {
  const [count, setCount] = createSignal(0);
  return (
    <div id="island-counter" data-hydrated="true" style="display:flex;gap:12px;align-items:center;">
      <button id="dec" type="button" onClick={() => setCount((c) => c - 1)}>-</button>
      <span id="count-val">{count()}</span>
      <button id="inc" type="button" onClick={() => setCount((c) => c + 1)}>+</button>
    </div>
  );
}
