import { createSignal } from 'solid-js';
export default function SolidCounter3() {
  const [count, setCount] = createSignal(0);
  return (
    <div id="island-counter-3" style="display:flex;gap:12px;align-items:center;">
      <button id="dec-3" type="button" onClick={() => setCount((c) => c - 3)}>-</button>
      <span id="count-val-3">{count()}</span>
      <button id="inc-3" type="button" onClick={() => setCount((c) => c + 3)}>+</button>
    </div>
  );
}
