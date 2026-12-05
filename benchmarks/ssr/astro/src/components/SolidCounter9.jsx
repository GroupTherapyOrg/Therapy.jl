import { createSignal } from 'solid-js';
export default function SolidCounter9() {
  const [count, setCount] = createSignal(0);
  return (
    <div id="island-counter-9" style="display:flex;gap:12px;align-items:center;">
      <button id="dec-9" type="button" onClick={() => setCount((c) => c - 9)}>-</button>
      <span id="count-val-9">{count()}</span>
      <button id="inc-9" type="button" onClick={() => setCount((c) => c + 9)}>+</button>
    </div>
  );
}
