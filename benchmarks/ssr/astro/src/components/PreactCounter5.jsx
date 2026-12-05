/** @jsxImportSource preact */
import { useState } from 'preact/hooks';
export default function PreactCounter5() {
  const [count, setCount] = useState(0);
  return (
    <div id="island-counter-5" style="display:flex;gap:12px;align-items:center;">
      <button id="dec-5" type="button" onClick={() => setCount((c) => c - 5)}>-</button>
      <span id="count-val-5">{count}</span>
      <button id="inc-5" type="button" onClick={() => setCount((c) => c + 5)}>+</button>
    </div>
  );
}
