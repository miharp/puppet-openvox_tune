# frozen_string_literal: true

# The simulated fleet. The builder writes Hiera data for these nodes, and the
# load generator runs as them, so both need the same answer for node N.
module Fleet
  DOMAIN = 'fleet.example.com'
  DATACENTERS = %w[ams fra nyc].freeze

  # Role by share of the fleet, in percent.
  ROLES = { 'base' => 34, 'web' => 25, 'app' => 20, 'db' => 10, 'cache' => 7, 'lb' => 3, 'monitoring' => 1 }.freeze

  Node = Struct.new(:index, :certname, :role, :datacenter, :environment, keyword_init: true)

  module_function

  # Walks the roles in an order that mixes them, so the first 100 nodes have
  # the same shares as the whole fleet.
  def node(index, feature_environments: 0)
    slot = (index * 37) % 100
    role = ROLES.find { |_, share| (slot -= share).negative? }.first
    # One node in 20 follows a feature branch.
    feature = feature_environments.positive? && (index % 20).zero?
    Node.new(
      index: index,
      certname: format('node%05d.%s', index, DOMAIN),
      role: role,
      datacenter: DATACENTERS[index % DATACENTERS.size],
      environment: feature ? "feature_#{((index / 20) % feature_environments) + 1}" : 'production',
    )
  end

  def nodes(count, feature_environments: 0)
    (1..count).map { |index| node(index, feature_environments: feature_environments) }
  end
end
