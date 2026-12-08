# frozen_string_literal: true

require 'spec_helper'

class MutableIncomingConnection < Pollen::IncomingConnection
  attr_accessor :terminate_at, :event
end

RSpec.describe Pollen::FiberBody do
  let(:on_close) { double(call: nil) }
  let(:connection) do
    MutableIncomingConnection.new(
      nil, double, 'pending', JSON.dump({ this: { is: 'the payload' } }), (Time.now + 60.minutes).to_i, on_close
    )
  end
  let(:pusher) { double }
  let(:body) do
    described_class.new.tap { |body| body.instance_variable_set(:@pusher, pusher) }
  end
  let(:fiber) do
    Fiber.new { |conn| body.execute!(conn) }
  end

  before do
    allow(pusher).to receive(:flush).and_return(true)
    allow(pusher).to receive(:close)
  end

  def expect_termination
    expect(pusher).to receive(:push).with(nil, event: 'terminated').ordered
    expect(pusher).to receive(:finish).ordered
    expect_close
  end

  def expect_close
    expect(pusher).to receive(:close)
    expect(on_close).to receive(:call)
  end

  describe 'handling a brand new connection' do
    before do
      expect(pusher).to receive(:write_headers)
      expect(pusher).to receive(:push).with(connection.payload, event: connection.event)
    end

    it 'initializes' do
      fiber.resume connection
      expect(fiber).to be_alive
    end

    it 'terminates' do
      connection.terminate_at = (Time.now - 1.second).to_i
      expect_termination
      fiber.resume connection
      expect(fiber).not_to be_alive
    end

    it 'pushes an heartbeat' do
      body.instance_variable_set(:@latest_heartbeat, (Time.zone.now - 6.seconds).to_i)
      expect(pusher).to receive(:client_gone?).and_return(false)
      expect(pusher).to receive(:comment)
      fiber.resume connection
    end

    it 'closes the connection at the heartbeat when the client is gone' do
      body.instance_variable_set(:@latest_heartbeat, (Time.zone.now - 6.seconds).to_i)
      expect(pusher).to receive(:client_gone?).and_return(true)
      expect(pusher).not_to receive(:comment)
      expect_close
      fiber.resume connection
      expect(fiber).not_to be_alive
    end

    it 'loops forever without pushing anything' do
      fiber.resume connection
      100.times { fiber.resume }
      expect(fiber).to be_alive
    end

    it 'pushes an event' do
      data = JSON.dump({})
      expect(pusher).to receive(:push).with(data, event: 'message')
      fiber.resume connection
      fiber.resume({ event: 'message', data: })
    end

    it 'completes' do
      data = JSON.dump({})
      expect(pusher).to receive(:push).with(data, event: 'completed').ordered
      expect_termination
      fiber.resume connection
      fiber.resume({ event: 'completed', data: })
      expect(fiber).not_to be_alive
    end

    it 'marks the stream as failed' do
      data = JSON.dump({})
      expect(pusher).to receive(:push).with(data, event: 'failed').ordered
      expect_termination
      fiber.resume connection
      fiber.resume({ event: 'failed', data: })
    end

    it 'waits for the client to take the end of the response before closing' do
      connection.terminate_at = (Time.now - 1.second).to_i
      expect_termination
      expect(pusher).to receive(:flush).and_return(false, false, true)
      fiber.resume connection
      expect(fiber).to be_alive
      fiber.resume
      expect(fiber).to be_alive
      fiber.resume
      expect(fiber).not_to be_alive
    end

    it 'closes the socket and gives its slot back when the client is gone' do
      expect(pusher).to receive(:flush).and_raise(Pollen::IOError)
      expect_close
      fiber.resume connection
      expect(fiber).not_to be_alive
    end

    it 'logs any other error, closes the socket and gives its slot back' do
      logger = double
      allow(Pollen).to receive(:logger).and_return(logger)
      expect(logger).to receive(:error).with(/RuntimeError: boom/)
      expect(pusher).to receive(:flush).and_raise('boom')
      expect_close
      expect { fiber.resume connection }.not_to raise_error
      expect(fiber).not_to be_alive
    end
  end
end
