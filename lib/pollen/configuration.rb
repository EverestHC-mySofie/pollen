# frozen_string_literal: true

module Pollen
  class Configuration
    attr_reader :owner_class, :channel_prefix, :redis

    def initialize
      super
      @owner_class = nil
      @channel_prefix = nil
      @redis = nil
    end

    def assign_defaults
      @owner_class = 'User'
      @channel_prefix = 'pollen:streams'
    end

    def root
      self
    end
  end

  class ServerConfiguration < Configuration
    UUID_REGEXP = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/

    attr_reader :concurrency, :heartbeat, :route_regexp, :failed_subscriber_wait_time,
                :write_timeout, :max_write_buffer_size, :max_connections_per_owner
    attr_accessor :authenticator, :stream_loader

    def initialize
      super
      @concurrency = 1
      @heartbeat = 5
      @route_regexp = %r{\A/pollen/streams/(#{UUID_REGEXP})\z}
      @authenticator = ->(_, _) {}
      @stream_loader = ->(owner, id, _request, _env) { Stream.find_by(owner: owner, id: id) }
      # Seconds before resubscribing to Redis after a failure, at least 1 after any other error
      @failed_subscriber_wait_time = 1
      # A client that takes nothing for this many seconds, or leaves this many bytes unread, is dropped
      @write_timeout = Pusher::DEFAULT_WRITE_TIMEOUT
      @max_write_buffer_size = Pusher::DEFAULT_MAX_BUFFER_SIZE
      # Connections an owner may keep open at once on a server (process), nil for no limit
      @max_connections_per_owner = 10
    end
  end

  class ControllerConfiguration < Configuration
    attr_reader :retention

    def initialize
      super
      @retention = 24.hours
    end
  end

  class CompositeConfiguration
    def initialize(*configs)
      @configs = configs
    end

    def method_missing(name, *_args, **_)
      @configs.each do |config|
        return config.send(name) if config.respond_to?(name) && !config.send(name).nil?
      end
      nil
    end

    def respond_to_missing?(name, _ = false)
      @configs.map { |config| config.respond_to?(name) }.any?
    end

    def root
      @configs.first
    end
  end

  class ConfigurationBuilder
    def initialize(configuration)
      @configuration = configuration
    end

    def authenticate(&block)
      @configuration.root.authenticator = block
    end

    def load_stream(&block)
      @configuration.root.stream_loader = block
    end

    def method_missing(name, *args, **_)
      @configuration.root.instance_variable_set("@#{name}", *args)
    end

    def respond_to_missing?(_name, _ = false)
      true
    end
  end

  module Configurable
    def configure
      yield ConfigurationBuilder.new(configuration)
    end
  end

  class Common
    include Configurable

    def configuration
      @configuration ||= Configuration.new.tap(&:assign_defaults)
    end
  end
end
