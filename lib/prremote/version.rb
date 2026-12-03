module Prremote
  VERSION = File.read(File.expand_path('../../VERSION', __dir__)).strip
  # The mruby release whose mrbc prremote downloads (see Mrbc / MrbcFetcher).
  MRUBY_VERSION = File.read(File.expand_path('../../MRUBY_VERSION', __dir__)).strip
end
