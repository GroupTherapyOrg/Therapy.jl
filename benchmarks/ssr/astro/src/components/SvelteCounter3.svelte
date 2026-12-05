<script>
  let count = $state(0);
</script>
<div id="island-counter-3" style="display:flex;gap:12px;align-items:center;">
  <button id="dec-3" type="button" onclick={() => count -= 3}>-</button>
  <span id="count-val-3">{count}</span>
  <button id="inc-3" type="button" onclick={() => count += 3}>+</button>
</div>
