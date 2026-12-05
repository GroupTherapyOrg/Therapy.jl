/** @jsxImportSource preact */
import { useState } from 'preact/hooks';
export default function PreactCounter7() {
  const [count, setCount] = useState(0);
  return (
    <div id="island-counter-7" style="display:flex;gap:12px;align-items:center;">
      <button id="dec-7" type="button" onClick={() => setCount((c) => c - 7)}>-</button>
      <span id="count-val-7">{count}</span>
      <button id="inc-7" type="button" onClick={() => setCount((c) => c + 7)}>+</button>
    </div>
  );
}
