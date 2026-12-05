import { createSignal } from 'solid-js';
export default function SolidCounter10() {
  const [count, setCount] = createSignal(0);
  return (
    <div id="island-counter-10" style="display:flex;gap:12px;align-items:center;">
      <button id="dec-10" type="button" onClick={() => setCount((c) => c - 10)}>-</button>
      <span id="count-val-10">{count()}</span>
      <button id="inc-10" type="button" onClick={() => setCount((c) => c + 10)}>+</button>
    </div>
  );
}
