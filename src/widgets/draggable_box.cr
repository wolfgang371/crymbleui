require "../core/widget"
require "../core/types"
require "../core/draggable"

module CrymbleUI
  # Container widget that makes its child draggable
  # Used by the DSL to wrap content in a draggable container
  #
  # ## Example
  # ```crystal
  # draggable(data: TextDragData.new("Task A")) do
  #   hstack(padding: 8.0, background_color: blue) do
  #     text("Task A")
  #   end
  # end
  # ```
  class DraggableBox < Widget
    include Draggable

    @drag_data : DragData?

    def initialize(@drag_data : DragData?, id : String? = nil)
      super(id: id)
    end

    def get_drag_data : DragData?
      @drag_data
    end

    include PassThrough # its size and its floors are its child's
  end
end
