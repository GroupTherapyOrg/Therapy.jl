<script>
  let count = $state(0);
</script>
<div id="island-counter-7" style="display:flex;gap:12px;align-items:center;">
  <button id="dec-7" type="button" onclick={() => count -= 7}>-</button>
  <span id="count-val-7">{count}</span>
  <button id="inc-7" type="button" onclick={() => count += 7}>+</button>
</div>
