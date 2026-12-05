import { component$, useSignal } from '@builder.io/qwik';

const Counter = component$(() => {
  const count = useSignal(0);
  return (
    <div id="island-counter" style="display:flex;gap:12px;align-items:center;">
      <button id="dec" type="button" onClick$={() => count.value--}>-</button>
      <span id="count-val">{count.value}</span>
      <button id="inc" type="button" onClick$={() => count.value++}>+</button>
    </div>
  );
});

const makeDistinctCounter = (idx: number) =>
  component$(() => {
    const count = useSignal(0);
    return (
      <div id={`island-counter-${idx}`} style="display:flex;gap:12px;align-items:center;">
        <button id={`dec-${idx}`} type="button" onClick$={() => count.value--}>-</button>
        <span id={`count-val-${idx}`}>{count.value}</span>
        <button id={`inc-${idx}`} type="button" onClick$={() => count.value++}>+</button>
      </div>
    );
  });

const C1 = makeDistinctCounter(1);
const C2 = makeDistinctCounter(2);
const C3 = makeDistinctCounter(3);
const C4 = makeDistinctCounter(4);
const C5 = makeDistinctCounter(5);
const C6 = makeDistinctCounter(6);
const C7 = makeDistinctCounter(7);
const C8 = makeDistinctCounter(8);
const C9 = makeDistinctCounter(9);
const C10 = makeDistinctCounter(10);
const ALL_COUNTERS = [C1, C2, C3, C4, C5, C6, C7, C8, C9, C10];

const sections = Array.from({ length: 40 }, (_, i) => ({
  id: i + 1,
  title: `Section ${i + 1}: Architecture & Reactivity Notes`,
  body: `Static server-rendered content block ${i + 1} with zero client-side JavaScript overhead. Islands architecture hydrates only interactive subtrees while leaving static prose untouched.`,
}));

export default component$<{ count?: number }>(({ count = 1 }) => {
  return (
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <title>Qwik 1.12 Resumable SSR Benchmark</title>
      </head>
      <body>
        <header><h1>SSR + Islands Benchmark</h1></header>
        <main>
          <section id="interactive-zone">
            {count === 1 ? (
              <Counter />
            ) : (
              ALL_COUNTERS.slice(0, count).map((Comp, i) => <Comp key={i} />)
            )}
          </section>
          {sections.map((s) => (
            <article key={s.id}>
              <h2>{s.title}</h2>
              <p>{s.body}</p>
            </article>
          ))}
        </main>
      </body>
    </html>
  );
});
