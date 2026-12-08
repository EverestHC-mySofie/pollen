# frozen_string_literal: true

module Pollen
  class Executor
    def initialize
      @events = {}
      @incoming = []
      @mutex = Mutex.new
      @event_loop = EventLoop.new
    end

    def start!
      @thread = Thread.new do
        start_loop
      end
      self
    end

    def push(stream_id, event, data)
      Rails.logger.info "Pushing data for stream #{stream_id}, event: #{event}"
      @mutex.synchronize do
        @events[stream_id] = { event:, data: }
      end
    end

    def accept(connection)
      Rails.logger.info "Creating connection for stream #{connection.stream_id}"
      @mutex.synchronize do
        @incoming << connection
      end
    end

    private

    # The thread serves every stream of its partition until the process ends: an error ends a tick,
    # never the loop.
    def start_loop
      loop do
        next_tick
      rescue StandardError => e
        Pollen.logger&.error "Pollen executor tick failed: #{e.class}: #{e.message}"
      end
    end

    def next_tick
      incoming = nil
      events = nil
      @mutex.synchronize do
        incoming = @incoming
        events = @events
        @events = {}
        @incoming = []
      end
      proceed(incoming, events)
    end

    def proceed(incoming, events)
      @event_loop.proceed(incoming, events).tap { sleep 0.01 }
    end
  end

  class Server
    include Configurable

    def initialize
      @partitioner = Partitioner.new(configuration)
      @connections = Hash.new(0)
      @connections_mutex = Mutex.new
    end

    def start!
      @executors = Array.new(configuration.concurrency).map do
        Executor.new.start!
      end
      Subscriber.new(self).start!
      @started = true
      self
    end

    def started?
      !!@started
    end

    def push(stream_id, *args)
      executor(stream_id).push(stream_id, *args)
    end

    def accept(socket, stream, on_close = nil)
      executor(stream.id).accept(
        IncomingConnection.new(
          stream.id, socket, stream.status, stream.payload, Time.now.to_i + stream.timeout, on_close
        )
      )
    end

    # Takes one of the owner's connection slots (`max_connections_per_owner`, unlimited when nil).
    # Returns the callable giving it back, called once whatever the number of calls, or nil when
    # the owner has no slot left.
    def reserve_connection(owner)
      key = owner_key(owner)
      releaser(key) if take_connection(key)
    end

    def open_connections(owner)
      @connections_mutex.synchronize { @connections.fetch(owner_key(owner), 0) }
    end

    def configuration
      return @configuration if @configuration

      @configuration = CompositeConfiguration.new(
        ServerConfiguration.new,
        Pollen.common.configuration
      )
    end

    private

    def take_connection(key)
      limit = configuration.max_connections_per_owner
      @connections_mutex.synchronize do
        return false if limit && @connections[key] >= limit

        @connections[key] += 1
      end
    end

    def releaser(key)
      released = false
      lambda do
        next if released

        released = true
        release_connection(key)
      end
    end

    def release_connection(key)
      @connections_mutex.synchronize do
        @connections[key] -= 1
        @connections.delete(key) unless @connections[key].positive?
      end
    end

    def owner_key(owner)
      owner.respond_to?(:id) ? [owner.class.name, owner.id] : owner
    end

    def executor(stream_id)
      @executors[@partitioner.partition(stream_id)]
    end
  end
end
