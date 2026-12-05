import { createSignal } from 'solid-js';
export default function SolidCounter6() {
  const [count, setCount] = createSignal(0);
  return (
    <div id="island-counter-6" style="display:flex;gap:12px;align-items:center;">
      <button id="dec-6" type="button" onClick={() => setCount((c) => c - 6)}>-</button>
      <span id="count-val-6">{count()}</span>
      <button id="inc-6" type="button" onClick={() => setCount((c) => c + 6)}>+</button>
    </div>
  );
}
