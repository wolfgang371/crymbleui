# One frame after `input`, and what it cost: the GPU ledger by counter name, plus what the frame did to the LAYER
# backends (their harness counters, summed - the ledger counts every surface, the window's composite and clear
# included, and counts a damage rect's clear as one more clear): "layer_primitives" (primitives drawn into a layer),
# "layer_blits" (a reallocated layer's copy of its old pixels), "layer_clear_regions" / "layer_clear_region_pixels"
# (a damage repaint's clears and their area). Second, the whole-layer clears the frame made.
def frame_ledger(renderer : CrymbleUI::Testing::TestRenderer, app : CrymbleUI::App, &) : {Hash(String, Int64), Int32}
  yield
  CrymbleUI::GpuWork.reset
  CrymbleUI::LayerRenderer.reset_frame_counters
  clears = renderer.layer_backend_clear_count
  before = frame_layer_work(renderer)
  renderer.render_frame(app)
  ledger = CrymbleUI::GpuWork.counter_names.zip(CrymbleUI::GpuWork.counter_snapshot).to_h
  frame_layer_work(renderer).each { |name, value| ledger[name] = value - before[name] }
  {ledger, renderer.layer_backend_clear_count - clears}
end

private def frame_layer_work(renderer : CrymbleUI::Testing::TestRenderer) : Hash(String, Int64)
  backends = renderer.layer_backends
  {"layer_primitives"          => backends.sum(0_i64, &.primitive_count),
   "layer_blits"               => backends.sum(0_i64, &.blit_count),
   "layer_clear_regions"       => backends.sum(0_i64, &.clear_region_count),
   "layer_clear_region_pixels" => backends.sum(0_i64, &.clear_region_pixels)}
end
