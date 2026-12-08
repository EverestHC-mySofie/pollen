# frozen_string_literal: true

require 'spec_helper'
require 'socket'
require 'timeout'

RSpec.describe Pollen::EventLoop do
  describe 'proceeding' do
    let(:incoming_connections) do
      Array.new(2) do
        Pollen::IncomingConnection.new(
          SecureRandom.uuid, nil, nil, nil, nil
        )
      end
    end

    let(:event_loop) { described_class.new }

    it 'starts a new fiber for each incoming connection' do
      fiber_doubles = [double(alive?: true), double(alive?: true)]
      body_doubles = [double, double]
      2.times do |i|
        expect(Pollen::FiberBody).to receive(:new).and_return(body_doubles[i])
        expect(body_doubles[i]).to receive(:execute!).with(incoming_connections[i])
        expect(Fiber).to receive(:new).and_yield(incoming_connections[i]).and_return(fiber_doubles[i])
        expect(fiber_doubles[i]).to receive(:resume).with(incoming_connections[i])
        expect(fiber_doubles[i]).to receive(:resume)
      end
      event_loop.proceed(incoming_connections, {})
    end

    it 'does not keep the fibers that ended when started' do
      fiber = double(alive?: false)
      allow(Fiber).to receive(:new).and_return(fiber)
      expect(fiber).to receive(:resume).once
      event_loop.proceed(incoming_connections.take(1), {})
      expect(event_loop.instance_variable_get(:@fibers)).to be_empty
    end

    describe 'resuming existing fibers' do
      let(:stream_ids) { Array.new(2) { SecureRandom.uuid } }
      let(:fiber_doubles) { [double(alive?: true), double(alive?: true)] }
      let(:event) { { event: 'message', data: '' } }
      let(:events) do
        {}.tap do |events|
          # Only define an event for the first fiber
          events[stream_ids.first] = event
        end
      end
      let(:fibers_tree) do
        {}.tap do |tree|
          tree[stream_ids.first] = [fiber_doubles.first]
          tree[stream_ids.last] = [fiber_doubles.last]
        end
      end

      before { event_loop.instance_variable_set :@fibers, fibers_tree }

      it 'resumes with an event if any and resumes otherwise' do
        expect(fiber_doubles.first).to receive(:resume).with(event)
        expect(fiber_doubles.last).to receive(:resume).with(nil)
        event_loop.proceed([], events)
      end

      it 'prunes the fibers that ended' do
        expect(fiber_doubles.first).to receive(:resume)
        expect(fiber_doubles.first).to receive(:alive?).and_return(false)
        expect(fiber_doubles.last).to receive(:resume).with(nil)
        event_loop.proceed([], {})
        expect(event_loop.instance_variable_get(:@fibers).keys).to eq [stream_ids.last]
      end

      it 'prunes a fiber that raised and resumes the others' do
        expect(fiber_doubles.first).to receive(:resume).and_raise('boom')
        expect(fiber_doubles.last).to receive(:resume).with(nil)
        expect { event_loop.proceed([], {}) }.not_to raise_error
        expect(event_loop.instance_variable_get(:@fibers).keys).to eq [stream_ids.last]
      end
    end

    describe 'with real connections' do
      let(:slow) { UNIXSocket.pair }
      let(:fast) { UNIXSocket.pair }
      let(:slow_stream) { SecureRandom.uuid }
      let(:fast_stream) { SecureRandom.uuid }

      after { (slow + fast).each { |s| s.close unless s.closed? } }

      def connection(stream_id, socket)
        Pollen::IncomingConnection.new(stream_id, socket, 'pending', nil, Time.now.to_i + 60)
      end

      it 'keeps serving the other streams while a client does not read' do
        event_loop.proceed([connection(slow_stream, slow.first), connection(fast_stream, fast.first)], {})
        payload = 'x' * (64 * 1024)
        Timeout.timeout(5) do
          50.times { event_loop.proceed([], { slow_stream => { event: 'update', data: payload } }) }
          event_loop.proceed([], { fast_stream => { event: 'completed', data: '{}' } })
        end
        received = fast.last.read_nonblock(65_536)
        expect(received).to include("event:completed\ndata:{}\n\n")
        expect(received).to end_with("0\r\n\r\n")
      end
    end
  end
end
