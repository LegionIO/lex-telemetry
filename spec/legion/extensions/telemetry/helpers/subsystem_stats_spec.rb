# frozen_string_literal: true

require 'spec_helper'
require 'sequel'
require 'legion/extensions/telemetry/helpers/subsystem_stats'

RSpec.describe Legion::Extensions::Telemetry::Helpers::SubsystemStats do
  let(:collector) { described_class }

  describe '.collect_transport' do
    context 'when Legion::Transport is not defined' do
      it 'returns nil' do
        hide_const('Legion::Transport')
        expect(collector.collect_transport).to be_nil
      end
    end

    context 'when Legion::Transport is defined' do
      it 'returns a hash or nil' do
        result = collector.collect_transport
        expect(result).to(satisfy { |r| r.nil? || r.is_a?(Hash) })
      end
    end
  end

  describe '.collect_cache' do
    context 'when Legion::Cache is not defined' do
      it 'returns nil' do
        hide_const('Legion::Cache')
        expect(collector.collect_cache).to be_nil
      end
    end

    context 'when Legion::Cache is defined' do
      it 'returns a hash or nil' do
        result = collector.collect_cache
        expect(result).to(satisfy { |r| r.nil? || r.is_a?(Hash) })
      end
    end
  end

  describe '.collect_data' do
    context 'when Legion::Data is not defined' do
      it 'returns nil' do
        hide_const('Legion::Data')
        expect(collector.collect_data).to be_nil
      end
    end

    it 'reports the live Sequel connection pool size' do
      database = Sequel.sqlite(max_connections: 2)
      allow(Legion::Data).to receive(:connected?).and_return(true)
      allow(Legion::Data).to receive(:connection).and_return(database)

      expect(collector.collect_data).to include(connected: true, pool_size: database.pool.size)
    end

    it 'logs and omits the subsystem when the connection fails' do
      allow(Legion::Data).to receive(:connection).and_raise(StandardError, 'password=secret')
      warnings = []
      allow(collector.log).to receive(:warn) { |message| warnings << message }

      expect(collector.collect_data).to be_nil
      expect(warnings.first).to match(/StandardError/)
      expect(warnings.first).not_to include('password=secret')
    end
  end

  describe '.collect_llm' do
    it 'returns the recent aggregate from the optional ledger owner' do
      reporter = Module.new
      stub_const('Legion::Extensions::Llm::Ledger::Runners::UsageReporter', reporter)
      allow(reporter).to receive(:summary).and_return(
        [{ request_count: 2, total_input_tokens: 30, total_output_tokens: 12,
           grand_total_tokens: 42, total_cost_usd: 0.25, avg_latency_ms: 125 }]
      )
      allow(Legion::Data).to receive(:connected?).and_return(true)
      stub_const('Legion::Data::Models::LLM::MessageInferenceMetric', Class.new)

      expect(collector.collect_llm).to include(
        source: :llm_ledger, scope: :shared_ledger, record_count: 2,
        total_input_tokens: 30, total_output_tokens: 12, total_tokens: 42
      )
    end

    it 'returns nil when the optional ledger is unavailable' do
      hide_const('Legion::Extensions::Llm::Ledger::Runners::UsageReporter')
      expect(collector.collect_llm).to be_nil
    end

    it 'logs handled ledger failures without the exception payload' do
      reporter = Module.new
      stub_const('Legion::Extensions::Llm::Ledger::Runners::UsageReporter', reporter)
      allow(reporter).to receive(:summary).and_raise(StandardError, 'api_key=secret')
      allow(Legion::Data).to receive(:connected?).and_return(true)
      stub_const('Legion::Data::Models::LLM::MessageInferenceMetric', Class.new)
      warnings = []
      allow(collector.log).to receive(:warn) { |message| warnings << message }

      expect(collector.collect_llm).to be_nil
      expect(warnings.first).to match(/StandardError/)
      expect(warnings.first).not_to include('api_key=secret')
    end
  end

  describe '.collect_extensions' do
    context 'when Legion::Extensions is defined' do
      it 'returns a hash or nil' do
        result = collector.collect_extensions
        expect(result).to(satisfy { |r| r.nil? || r.is_a?(Hash) })
      end
    end
  end

  describe '.collect_gaia' do
    context 'when Legion::Gaia is not defined' do
      it 'returns nil' do
        hide_const('Legion::Gaia')
        expect(collector.collect_gaia).to be_nil
      end
    end

    it 'reports the owner status tick mode, not a phase' do
      gaia = Module.new
      gaia.define_singleton_method(:status) do
        { started: true, tick_count: 7, tick_mode: :active, active_phase: :invented }
      end
      stub_const('Legion::Gaia', gaia)

      expect(collector.collect_gaia).to eq(started: true, tick_count: 7, tick_mode: 'active')
    end
  end
end
