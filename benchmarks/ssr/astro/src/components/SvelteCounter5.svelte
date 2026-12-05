<script>
  let count = $state(0);
</script>
<div id="island-counter-5" style="display:flex;gap:12px;align-items:center;">
  <button id="dec-5" type="button" onclick={() => count -= 5}>-</button>
  <span id="count-val-5">{count}</span>
  <button id="inc-5" type="button" onclick={() => count += 5}>+</button>
</div>
