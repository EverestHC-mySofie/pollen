# frozen_string_literal: true

require 'redis'

module Pollen
  class Subscriber
    def initialize(server)
      @server = server
    end

    def start!
      if redis.nil?
        raise Errors::InvalidConfiguration,
              'Redis not set, please assign a Redis client in server configuration'
      end
      spawn_thread!
    end

    private

    # The thread resubscribes after any error: without it, no stream would get an event again.
    def spawn_thread!
      Thread.new do
        loop do
          subscribe!
        rescue RedisClient::Error => e
          on_failure! "Lost connection to Redis: #{e.message}", wait_time
        rescue StandardError => e
          on_failure! "Subscriber failed: #{e.class}: #{e.message}", [wait_time, 1].max
        end
      end
    end

    def on_failure!(message, time)
      sleep time if time.positive?
      Pollen.logger&.warn "#{message}, restarting"
    end

    def wait_time
      @server.configuration.failed_subscriber_wait_time.to_f
    end

    def subscribe!
      redis.psubscribe("#{channel_prefix}:*") do |on|
        on.pmessage do |_, channel, message|
          event, data = message.split(':', 2)
          stream_id = stream_id_from_channel(channel)
          @server.push(stream_id, event, data) unless stream_id.blank? || event.blank?
        end
      end
    end

    def stream_id_from_channel(channel)
      channel_regexp.match(channel)&.captures&.first
    end

    def channel_regexp
      @channel_regexp ||= /\A#{Regexp.escape(channel_prefix)}:(#{ServerConfiguration::UUID_REGEXP})\z/
    end

    def channel_prefix
      @channel_prefix ||= Pollen.server.configuration.channel_prefix
    end

    def redis
      @redis ||= @server.configuration.redis
    end
  end
end
