module CrymbleUI
  # THE KEY OF A WEAK TABLE: a table that holds its objects by WeakRef must not key them by their address - the GC
  # scans a Hash's keys conservatively, and a plain object_id (the address) holds the object it names alive. The
  # address complemented (Boehm's GC_HIDE_POINTER) names it without holding it. A key outlives its object: the entry
  # it finds may be a gone object's, or one a later object at the same address put there - compare the WeakRef's value.
  module WeakKey
    def self.of(object : Reference) : UInt64
      ~object.object_id
    end
  end
end
