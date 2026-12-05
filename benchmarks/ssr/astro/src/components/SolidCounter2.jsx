import { createSignal } from 'solid-js';
export default function SolidCounter2() {
  const [count, setCount] = createSignal(0);
  return (
    <div id="island-counter-2" style="display:flex;gap:12px;align-items:center;">
      <button id="dec-2" type="button" onClick={() => setCount((c) => c - 2)}>-</button>
      <span id="count-val-2">{count()}</span>
      <button id="inc-2" type="button" onClick={() => setCount((c) => c + 2)}>+</button>
    </div>
  );
}
