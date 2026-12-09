module CrymbleUI
  # ONE STEP OF SEVERAL THAT MUST ALL RUN - a teardown's: each widget told it leaves, each layer and each widget on
  # it released, each overlay closed, each app released. The exception the block raised, or nil: the caller runs
  # its next step whatever this one raised (an app's hook), and raises the first failure after the last.
  def self.attempt(&) : Exception?
    yield
    nil
  rescue ex
    ex
  end
end
