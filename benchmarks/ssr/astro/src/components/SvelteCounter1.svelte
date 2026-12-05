<script>
  let count = $state(0);
</script>
<div id="island-counter" style="display:flex;gap:12px;align-items:center;">
  <button id="dec" type="button" onclick={() => count -= 1}>-</button>
  <span id="count-val">{count}</span>
  <button id="inc" type="button" onclick={() => count += 1}>+</button>
</div>
