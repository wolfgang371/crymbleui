module CrymbleUI
  # A STABLE HASH: an object that sits in a Set or keys a Hash on the frame's paths (a Source or node - VersionSource -,
  # a Widget, a Layer) hashes by WHEN it was made, not WHERE: a serial given at creation. Reference#hash mixes the
  # address, so a set's bucket walks - their probe lengths - followed where the allocator happened to put its keys, and
  # an inert allocation anywhere moved the scorecard's exact instruction counts by up to ~100 K a cycle
  # (tools/scorecard.sh --layout-noise). Creation order is deterministic, so the same work walks the same buckets.
  # Equality stays identity (Reference#==): a hash only picks the bucket, `==` decides membership - so two objects that
  # share a serial (after 2^32 creations, or two threads creating at once, or a `dup`) cost one probe more and are
  # never confused. 32 bits suffice: Crystal's Hash keeps 32 bits of any hash. Include it as the class's first
  # declaration: its field then takes the 4 bytes after the type id, where they are free.
  # A container that must hash by identity whatever `hash` says (compare_by_identity hashes object_id) is not stable;
  # one keyed by such an object is plain. Spec: spec/core/stable_hash_spec.cr.
  module StableHash
    # The last serial given. A spec sets it back to make a run of creations again (the run then hashes as it did)
    class_property last : UInt32 = 0_u32

    # The next serial: one process-wide counter, wrapping
    def self.next : UInt32
      @@last &+= 1
    end

    @hash_serial : UInt32 = ::CrymbleUI::StableHash.next

    def hash(hasher)
      @hash_serial.hash(hasher)
    end
  end
end
