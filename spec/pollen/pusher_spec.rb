# frozen_string_literal: true

require 'spec_helper'
require 'socket'
require 'timeout'

RSpec.describe Pollen::Pusher do
  let(:sockets) { UNIXSocket.pair }
  let(:socket) { sockets.first }
  let(:client) { sockets.last }
  let(:pusher) { described_class.new(socket) }

  after { sockets.each { |s| s.close unless s.closed? } }

  def received
    client.read_nonblock(1024 * 1024, exception: false).then { |data| data.is_a?(String) ? data : '' }
  end

  it 'writes headers' do
    pusher.write_headers
    expect(received).to eq "HTTP/1.1 200\nContent-Type: text/event-stream\nTransfer-Encoding: chunked\n" \
                           "X-Accel-Buffering: no\nCache-Control: no-cache\n\n"
  end

  it 'writes a comment' do
    pusher.comment
    expect(received).to eq "3\r\n:\n\n\r\n"
  end

  it 'pushes an event' do
    pusher.push('DATA', event: 'message')
    expect(received).to eq "19\r\nevent:message\ndata:DATA\n\n\r\n"
  end

  it 'pushes an event without data' do
    pusher.push(nil, event: 'terminated')
    expect(received).to eq "12\r\nevent:terminated\n\n\r\n"
  end

  it 'pushes multibyte payloads with their size in bytes' do
    pusher.push('é', event: 'message')
    expect(received.force_encoding('UTF-8')).to eq "17\r\nevent:message\ndata:é\n\n\r\n"
  end

  it 'gives each line of the payload its own data field' do
    pusher.push("one\r\ntwo\rthree\n\nevent:completed", event: 'message')
    expect(received).to eq "47\r\nevent:message\ndata:one\ndata:two\ndata:three\ndata:\ndata:event:completed\n\n\r\n"
  end

  it 'removes line breaks from event names' do
    pusher.push(nil, event: "message\r\n\r\nevent:completed")
    expect(received).to eq "1e\r\nevent:messageevent:completed\n\n\r\n"
  end

  it 'writes the last chunk' do
    pusher.finish
    expect(received).to eq "0\r\n\r\n"
  end

  it 'closes the socket, once' do
    pusher.close
    expect(socket).to be_closed
    expect { pusher.close }.not_to raise_error
  end

  it 'tells whether the client closed its side' do
    expect(pusher.client_gone?).to be false
    client.close
    expect(pusher.client_gone?).to be true
  end

  it 'raises an IOError when the client is gone' do
    client.close
    expect { pusher.comment }.to raise_error(Pollen::IOError)
  end

  describe 'with a client that does not read' do
    let(:payload) { 'x' * (64 * 1024) }

    def fill(pusher)
      Timeout.timeout(5) do
        loop { break unless pusher.push(payload, event: 'message') }
      end
    end

    it 'never blocks and keeps what the socket does not take' do
      expect(fill(pusher)).to be_nil
      expect(pusher.flush).to be false
    end

    it 'writes what was kept once the client reads' do
      fill(pusher)
      Timeout.timeout(5) do
        received until pusher.flush
      end
      expect(pusher.flush).to be true
    end

    it 'gives up when the socket took nothing for the write timeout' do
      pusher = described_class.new(socket, write_timeout: 0.01)
      fill(pusher)
      sleep 0.02
      expect { pusher.flush }.to raise_error(Pollen::IOError, /write timeout/)
    end

    it 'gives up when the buffer grows past its maximum size' do
      pusher = described_class.new(socket, max_buffer_size: 256 * 1024)
      expect do
        Timeout.timeout(5) { loop { pusher.push(payload, event: 'message') } }
      end.to raise_error(Pollen::IOError, /buffer full/)
    end
  end
end
