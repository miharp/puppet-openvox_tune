# frozen_string_literal: true

# Summarizes a benchmark run as Markdown:
#
#   ruby report.rb RESULTS_DIR [--samples samples.jsonl] [--warmup 2] [--timeline 10]
require 'csv'
require 'json'
require 'optparse'
require_relative 'fleet'

options = { samples: nil, warmup: 2.0, timeline: nil }
dir = OptionParser.new do |o|
  o.on('--samples FILE', "sample.rb's output (RESULTS_DIR/samples.jsonl)") { |v| options[:samples] = v }
  o.on('--warmup MINUTES', Float, 'minutes to leave out at the start of each fleet size (2)') { |v| options[:warmup] = v }
  o.on('--timeline MINUTES', Float, 'also show the run in parts of this length, warm-up included') { |v| options[:timeline] = v }
end.parse!.first or abort 'Give the results directory'

META = JSON.parse(File.read(File.join(dir, 'meta.json')), symbolize_names: true)
STEP = META[:minutes] * 60
Request = Struct.new(:at, :node, :kind, :status, :ms, :bytes)
Run = Struct.new(:at, :fleet, :node, :role, :environment, :lag, :seconds, :result)

def rows(dir, name)
  Dir[File.join(dir, "#{name}-*.csv")].flat_map { |path| CSV.read(path) }
end
REQUESTS = rows(dir, 'requests').map { |r| Request.new(r[0].to_f, r[1].to_i, r[2], r[3], r[4].to_f, r[5].to_i) }.sort_by(&:at)
RUNS = rows(dir, 'runs').map { |r| Run.new(r[0].to_f, r[1].to_i, r[2].to_i, r[3], r[4], r[5]&.to_f, r[6]&.to_f, r[7]) }.sort_by(&:at)
samples_file = options[:samples] || File.join(dir, 'samples.jsonl')
SAMPLES = if File.exist?(samples_file)
            File.readlines(samples_file).map { |line| JSON.parse(line, symbolize_names: true) }.each { |s| s[:at] = s[:time] - META[:start] }
          else
            []
          end

def percentile(values, share)
  return nil if values.empty?

  values.sort[((values.size - 1) * share).round]
end

def show(value, unit = '')
  return '–' if value.nil?

  "#{if value.is_a?(Float)
       value.round((value.abs < 10) ? 1 : 0)
     else
       value
     end}#{unit}"
end

def seconds(milliseconds)
  return '–' unless milliseconds

  (milliseconds < 1000) ? "#{milliseconds.round} ms" : format('%.2f s', milliseconds / 1000)
end

def average(values)
  values.empty? ? nil : values.sum / values.size.to_f
end

def table(title, header, lines)
  puts "\n### #{title}\n\n"
  [header, header.each_index.map { |i| i.zero? ? ':--' : '--:' }, *lines].each { |cells| puts "| #{cells.join(' | ')} |" }
end

def within(list, from, to)
  list.select do |item|
    at = item.is_a?(Hash) ? item[:at] : item.at
    at >= from && at < to
  end
end

# The figures for one period, from the agents' side and the server's.
def agent_cells(from, to)
  runs = within(RUNS, from, to)
  requests = within(REQUESTS, from, to)
  catalogs = requests.select { |r| r.kind == 'catalog' && r.status == '200' }.map(&:ms)
  results = runs.map(&:result).tally
  [show(runs.size / ((to - from) / 60)), results.fetch('ok', 0), results.fetch('failed', 0) + results.fetch('crashed', 0), results.fetch('skipped', 0) + results.fetch('unfinished', 0),
   seconds(percentile(catalogs, 0.5)), seconds(percentile(catalogs, 0.95)), seconds(catalogs.max), *[0.5, 0.95].map { |share| show(percentile(runs.map(&:seconds).compact, share), ' s') },]
end
AGENT_HEADER = ['Runs/min', 'OK', 'Failed', 'Not started or finished', 'Catalog p50', 'p95', 'Max', 'Whole run p50', 'Whole run p95'].freeze

def server_cells(from, to)
  samples = within(SAMPLES, from, to)
  return Array.new(SERVER_HEADER.size, '–') if samples.empty?

  server = samples.map { |s| s[:server] }.reject(&:empty?)
  gc = server.map { |s| s[:gc_ms] }.compact
  [show(average(samples.map { |s| s[:busy] }), ' %'), show(samples.map { |s| s[:steal] }.max, ' %'),
   show(average(server.map { |s| s[:jrubies] - s[:free] if s[:free] }.compact)), show(server.map { |s| s[:waiting] }.compact.max),
   show(samples.map { |s| s.dig(:rss, :puppetserver) }.compact.max), show(server.map { |s| s[:old_used] }.compact.min),
   show((gc.size > 1) ? (gc.last - gc.first) / ((samples.last[:at] - samples.first[:at]) * 10) : nil, ' %'),
   show(server.map { |s| s[:code_used] }.compact.max), show(samples.map { |s| s.dig(:openvoxdb, :queue) }.compact.max),]
end
SERVER_HEADER = ['CPU busy', 'Steal, max', 'JRubies in use', 'Waiting for one, max', 'Server RSS, MB', 'Old gen, min MB', 'Time in GC',
                 'Code cache, MB', 'OpenVoxDB queue, max',].freeze

puts "#{META[:nodes]} nodes, #{META[:pattern]} pattern, a run every #{META[:interval].round} minutes, #{META[:minutes]} minutes per fleet size"
steps = META[:fleet].each_with_index.map { |size, i| [size, (i * STEP) + (options[:warmup] * 60), (i + 1) * STEP] }
table('Agents', ['Fleet', *AGENT_HEADER], steps.map { |size, from, to| [size, *agent_cells(from, to)] })
table('Server', ['Fleet', *SERVER_HEADER], steps.map { |size, from, to| [size, *server_cells(from, to)] }) if SAMPLES.any?

steps.last(1).each do |size, from, to|
  requests = within(REQUESTS, from, to)
  time = requests.sum(&:ms)
  table("Requests with #{size} nodes", ['Request', 'Per minute', 'p50', 'p95', 'Share of time', 'Not 200'],
        requests.group_by(&:kind).sort_by { |_, list| -list.sum(&:ms) }.map do |kind, list|
          [kind, show(list.size / ((to - from) / 60)), seconds(percentile(list.map(&:ms), 0.5)), seconds(percentile(list.map(&:ms), 0.95)),
           show(100 * list.sum(&:ms) / time, ' %'), list.count { |r| r.status != '200' },]
        end)
  table("Catalogs with #{size} nodes", ['Role', 'Catalogs', 'Size, KB', 'p50', 'p95'],
        requests.select { |r| r.kind == 'catalog' && r.status == '200' }.group_by { |r| Fleet.node(r.node).role }.sort_by { |_, list| -list.size }.map do |role, list|
          [role, list.size, list.map(&:bytes).max / 1024, seconds(percentile(list.map(&:ms), 0.5)), seconds(percentile(list.map(&:ms), 0.95))]
        end)
end

if options[:timeline]
  length = options[:timeline] * 60
  parts = (0...(META[:fleet].size * STEP / length).ceil).map { |i| [i * length, (i + 1) * length] }
  table('Over time', ['Minutes', *AGENT_HEADER], parts.map { |from, to| [(to / 60).round, *agent_cells(from, to)] })
  table('Server over time', ['Minutes', *SERVER_HEADER], parts.map { |from, to| [(to / 60).round, *server_cells(from, to)] }) if SAMPLES.any?
end

lag = percentile(RUNS.map(&:lag).compact, 0.95)
puts "\nThe load generator started 95 % of the runs within #{show(lag, ' s')} of their time."
puts '**It did not keep up, so these figures are not valid.** Use more CPUs or more --processes.' if lag && lag > 1
