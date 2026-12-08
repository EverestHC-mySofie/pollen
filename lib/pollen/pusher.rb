# frozen_string_literal: true

module Pollen
  class IOError < StandardError; end

  # Writes a stream's HTTP response to its hijacked socket without ever blocking: the executor's thread
  # serves every stream of its partition, so a client that stops reading must not stall the others.
  # What the socket does not take at once stays in a buffer, flushed on the next ticks; the connection
  # is given up (IOError) when that buffer grows past its maximum size or when the socket has taken
  # nothing for the write timeout.
  class Pusher
    DEFAULT_WRITE_TIMEOUT = 30
    DEFAULT_MAX_BUFFER_SIZE = 1024 * 1024
    LINE_BREAK = /\r\n|\r|\n/

    def initialize(socket, write_timeout: nil, max_buffer_size: nil)
      @socket = socket
      @write_timeout = write_timeout || DEFAULT_WRITE_TIMEOUT
      @max_buffer_size = max_buffer_size || DEFAULT_MAX_BUFFER_SIZE
      @buffer = String.new(encoding: Encoding::BINARY)
      @stalled_since = nil
    end

    def write_headers
      socket_puts headers.join("\n")
      socket_puts
    end

    def comment
      write_chunk ":\n\n"
    end

    # The event name loses any line break and each line of the payload gets its own `data:` field,
    # so neither can end the event early nor forge another one.
    def push(payload, event:)
      write_chunk ["event:#{event.to_s.delete("\r\n")}", *data_fields(payload), "\n"].join("\n")
    end

    # Queues the last chunk: the response is complete once `flush` returns true.
    def finish
      socket_puts "0\r\n\r\n"
    end

    # Writes what the socket takes without blocking. True when nothing is left to write.
    def flush # rubocop:disable Naming/PredicateMethod -- it writes, then tells whether all went out
      until @buffer.empty?
        written = write(@buffer)
        break stalled! unless written.is_a?(Integer)

        written!(written)
      end
      @buffer.empty?
    end

    # True once the client closed its side. It sends nothing after its request, so end of file is all a
    # read can find; a write would only fail on the second attempt after the close.
    def client_gone?
      @socket.read_nonblock(1, exception: false).nil?
    rescue StandardError
      true
    end

    def close
      @socket.close unless @socket.closed?
    rescue StandardError
      # Already gone
    end

    private

    def data_fields(payload)
      return [] if payload.nil?

      payload = payload.to_s
      # include? is ten times faster than a regexp on payloads without line breaks, the usual case
      return ["data:#{payload}"] unless payload.include?("\n") || payload.include?("\r")

      payload.split(LINE_BREAK, -1).map { |line| "data:#{line}" }
    end

    def written!(bytes)
      @buffer = bytes == @buffer.bytesize ? @buffer.clear : @buffer.byteslice(bytes..)
      @stalled_since = nil
    end

    # Raises once the socket has taken nothing for the write timeout
    def stalled!
      @stalled_since ||= now
      raise IOError, 'Client too slow, write timeout reached' if now - @stalled_since > @write_timeout
    end

    def write_chunk(data)
      socket_puts [data.bytesize.to_s(16), data, ''].join("\r\n")
    end

    def headers
      [
        'HTTP/1.1 200',
        'Content-Type: text/event-stream',
        'Transfer-Encoding: chunked',
        'X-Accel-Buffering: no',
        'Cache-Control: no-cache'
      ]
    end

    # IO#puts' bytes (a line break unless the data ends with one). Written at once when nothing is
    # pending, the usual case, else (or what the socket did not take) queued behind what is.
    def socket_puts(data = nil)
      data = data.to_s
      data = "#{data}\n" unless data.end_with?("\n")
      return enqueue(data) unless @buffer.empty?

      written = write(data)
      return true if written == data.bytesize

      enqueue(written.is_a?(Integer) ? data.byteslice(written..) : data)
    end

    def enqueue(data)
      @buffer << data.b
      raise IOError, 'Client too slow, write buffer full' if @buffer.bytesize > @max_buffer_size

      flush
    end

    # The bytes written, or :wait_writable (:wait_readable on TLS sockets) when the socket takes none
    def write(data)
      @socket.write_nonblock(data, exception: false)
    rescue StandardError
      raise IOError
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
