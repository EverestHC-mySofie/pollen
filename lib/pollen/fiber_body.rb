# frozen_string_literal: true

module Pollen
  class FiberBody
    def initialize
      @latest_heartbeat = Time.now.to_i
    end

    # Never raises: an exception would end the executor's tick for every other stream. Whatever
    # happens, the socket is closed and the connection's slot given back (`on_close`).
    def execute!(connection)
      init!(connection)
      serve!
    rescue IOError
      # The client is gone or too slow: the Fiber dies
    rescue StandardError => e
      Pollen.logger&.error "Stream #{connection&.stream_id} failed: #{e.class}: #{e.message}"
    ensure
      close!
    end

    def init!(connection)
      @connection = connection
      @heartbeat = configuration.heartbeat
      pusher.write_headers
    end

    def serve!
      pusher.push(@connection.payload, event: @connection.event)
      loop! if pending?(@connection.event)
      pusher.push(nil, event: 'terminated')
      pusher.finish
      drain!
    end

    def loop!
      while Time.now.to_i < @connection.terminate_at
        pusher.flush
        heartbeat!
        event = Fiber.yield
        next unless event

        pusher.push(event[:data], event: event[:event])
        @latest_heartbeat = Time.now.to_i
        break if completed?(event[:event])
      end
    end

    # Waits, a tick at a time, for the socket to take the end of the response. Bounded by the
    # pusher's write timeout.
    def drain!
      Fiber.yield until pusher.flush
    end

    def completed?(event)
      %w[completed failed].include?(event)
    end

    def pending?(event)
      !completed?(event)
    end

    def heartbeat!
      return unless Time.now.to_i > @latest_heartbeat + @heartbeat
      raise IOError, 'Client gone' if pusher.client_gone?

      pusher.comment
      @latest_heartbeat = Time.now.to_i
    end

    def pusher
      @pusher ||= Pusher.new(
        @connection.socket,
        write_timeout: configuration.write_timeout,
        max_buffer_size: configuration.max_write_buffer_size
      )
    end

    private

    def close!
      @pusher&.close
      @connection&.on_close&.call
    end

    def configuration
      Pollen.server.configuration
    end
  end
end
