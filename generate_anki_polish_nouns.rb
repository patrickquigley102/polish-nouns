#!/usr/bin/env ruby
# frozen_string_literal: true

require 'net/http'
require 'uri'
require 'csv'
require 'set'
require 'json'
require 'cgi'

UNIMORPH_PL_URLS = [
  'https://raw.githubusercontent.com/unimorph/pol/master/pol',
  'https://raw.githubusercontent.com/unimorph/Polish/master/pol'
].freeze

CASE_MAP = {
  'GEN' => 'gen',
  'DAT' => 'dat',
  'ACC' => 'acc',
  'INS' => 'instr',
  'LOC' => 'loc'
}.freeze

NUM_MAP = {
  'SG' => 'sing',
  'PL' => 'pl'
}.freeze

GENDER_ORDER = %w[MASC MASC-F MASC-N FEM NEUT].freeze
GENDER_MAP = {
  'MASC' => 'masc',
  'MASC-F' => 'masc',
  'MASC-N' => 'masc',
  'FEM' => 'fem',
  'NEUT' => 'neut'
}.freeze

NOTE_FRONT_TAG = 'TagOnFrontForwardOnlyDupsOK'

def fetch_unimorph_polish
  last_err = nil
  UNIMORPH_PL_URLS.each do |url|
    begin
      uri = URI(url)
      res = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https') do |http|
        http.read_timeout = 30
        http.open_timeout = 30
        req = Net::HTTP::Get.new(uri)
        http.request(req)
      end
      if res.is_a?(Net::HTTPSuccess)
        body = res.body
        # Force UTF-8 and scrub invalid bytes so Unicode regex works
        return body.force_encoding('UTF-8').scrub
      else
        last_err = "HTTP #{res.code}"
      end
    rescue StandardError => e
      last_err = e
    end
  end
  raise "Failed to fetch UniMorph Polish dataset. Last error: #{last_err}"
end

def parse_unimorph(tsv)
  entries = []
  tsv.each_line do |line|
    line = line.force_encoding('UTF-8').scrub
    next if line.strip.empty? || line.start_with?('#')
    parts = line.split("\t")
    next unless parts.length >= 3
    lemma = parts[0].to_s.force_encoding('UTF-8').scrub
    form  = parts[1].to_s.force_encoding('UTF-8').scrub
    feats = parts[2].to_s.strip
    feats_set = feats.empty? ? Set.new : Set.new(feats.split(';'))
    entries << [lemma, form, feats_set]
  end
  entries
end

def noun?(feats_set)
  feats_set.include?('N') || feats_set.include?('NOUN')
end

## --- Frequency list categorization -----------------------------------------
FREQ_URL = 'https://raw.githubusercontent.com/frekwencja/most-common-words-multilingual/main/data/wordfrequency.info/pl.txt'

# Additional source: 1000 common Polish words
FREQ2_URL = 'https://raw.githubusercontent.com/bukowa/1000-common-words/master/Polish-1000-common.txt'

def fetch_frequency_list(cache_path)
  if File.exist?(cache_path)
    return File.read(cache_path)
  end
  uri = URI(FREQ_URL)
  res = Net::HTTP.start(uri.host, uri.port, use_ssl: true) do |http|
    http.read_timeout = 30
    http.open_timeout = 20
    req = Net::HTTP::Get.new(uri)
    http.request(req)
  end
  raise "Failed to fetch frequency list: HTTP #{res.code}" unless res.is_a?(Net::HTTPSuccess)
  body = res.body.to_s.force_encoding('UTF-8').scrub
  File.open(cache_path, 'w') { |f| f.write(body) }
  body
end

def build_frequency_index(freq_text)
  index = {}
  rank = 0
  freq_text.each_line do |line|
    word = line.to_s.strip
    next if word.empty? || word.start_with?('#')
    token = word.split(/\s+/).first.to_s
    next if token.empty?
    rank += 1
    index[token.downcase] ||= rank
  end
  index
end

def category_for_rank(rank)
  return 'c2' if rank.nil?
  return 'c1' if rank >= 1 && rank <= 7000
  'c2'
end

def fetch_frequency_list2(cache_path)
  if File.exist?(cache_path)
    return File.read(cache_path)
  end
  uri = URI(FREQ2_URL)
  res = Net::HTTP.start(uri.host, uri.port, use_ssl: true) do |http|
    http.read_timeout = 30
    http.open_timeout = 20
    req = Net::HTTP::Get.new(uri)
    http.request(req)
  end
  raise "Failed to fetch 1000-common-words list: HTTP #{res.code}" unless res.is_a?(Net::HTTPSuccess)
  body = res.body.to_s.force_encoding('UTF-8').scrub
  File.open(cache_path, 'w') { |f| f.write(body) }
  body
end

def build_frequency2_set(freq2_text)
  set = Set.new
  freq2_text.each_line do |line|
    word = line.to_s.strip
    next if word.empty? || word.start_with?('#')
    token = word.split(/\s+/).first.to_s
    next if token.empty?
    set.add(token.downcase)
  end
  set
end

GT_ENDPOINT = 'https://translate.googleapis.com/translate_a/single'
GT_ERRORS = []

def gt_translate(text, source: 'pl', target: 'en')
  params = {
    client: 'gtx', sl: source, tl: target, dt: 't', q: text
  }
  uri = URI(GT_ENDPOINT)
  uri.query = URI.encode_www_form(params)
  res = Net::HTTP.start(uri.host, uri.port, use_ssl: true) do |http|
    http.read_timeout = 20
    http.open_timeout = 10
    req = Net::HTTP::Get.new(uri)
    http.request(req)
  end
  unless res.is_a?(Net::HTTPSuccess)
    # Log non-success responses (e.g., 429 rate limiting)
    GT_ERRORS << {
      query: text,
      stage: 'http',
      code: res.code,
      message: res.message,
      headers: res.to_hash.transform_values { |v| v.is_a?(Array) ? v.first : v } ,
      body: res.body.to_s.force_encoding('UTF-8').scrub[0, 500]
    }
    return nil
  end
  body = res.body.to_s.force_encoding('UTF-8').scrub
  json = JSON.parse(body) rescue nil
  unless json && json[0].is_a?(Array)
    GT_ERRORS << { query: text, stage: 'parse', code: res.code, body: body[0, 500] }
    return nil
  end
  # Concatenate translated segments
  translated = json[0].map { |seg| seg[0].to_s }.join(' ').strip
  if translated.empty?
    GT_ERRORS << { query: text, stage: 'empty', code: res.code }
    return nil
  end
  # Keep a short gloss
  short = translated.split(/[;\n]/).first.to_s.strip
  short = short.split('—').first.to_s.strip
  short = short.split(':').first.to_s.strip
  short = short.split(',').first.to_s.strip
  short.empty? ? translated : short
end

def load_cache(path)
  return {} unless path && File.exist?(path)
  JSON.parse(File.read(path), symbolize_names: false) rescue {}
end

def save_cache(path, cache)
  return unless path
  File.open(path, 'w') { |f| f.write(JSON.pretty_generate(cache)) }
end

def build_gt_gloss_map(lemmas, limit: nil, delay: 0.15, cache_path: nil)
  out = {}
  cache = load_cache(cache_path)
  count = 0
  lemmas.each do |lemma|
    break if limit && count >= limit
    if cache.key?(lemma)
      out[lemma] = cache[lemma]
      count += 1
      next
    end
    gloss = gt_translate(lemma)
    out[lemma] = gloss
    cache[lemma] = gloss
    count += 1
    sleep delay if delay && delay > 0
  end
  save_cache(cache_path, cache)
  out
end

def extract_gender(feats_set)
  GENDER_ORDER.each do |key|
    return GENDER_MAP[key] if feats_set.include?(key)
  end
  return 'fem'  if feats_set.include?('FEM')
  return 'neut' if feats_set.include?('NEUT')
  return 'masc' if feats_set.include?('MASC') || feats_set.include?('MASC-F') || feats_set.include?('MASC-N')
  nil
end

def collect_noun_forms(entries, max_lemmas: 500)
  lemma_gender = {}
  forms = Hash.new { |h, k| h[k] = Set.new }
  ordered_lemmas = []

  entries.each do |lemma, form, feats|
    next unless noun?(feats)
    # require at least one alphabetic character
    next unless lemma.match?(/\p{L}/u)

    case_tag = nil
    num_tag = nil

    feats.each do |f|
      case_tag = CASE_MAP[f] if CASE_MAP.key?(f)
      num_tag  = NUM_MAP[f]  if NUM_MAP.key?(f)
    end

    next if case_tag.nil? || num_tag.nil?

    g = extract_gender(feats)
    lemma_gender[lemma] ||= g if g

    ordered_lemmas << lemma unless ordered_lemmas.include?(lemma)

    forms[[lemma, case_tag, num_tag]] << form
  end

  # Deterministic order
  ordered_lemmas = ordered_lemmas.uniq.sort
  selected_lemmas = max_lemmas.nil? ? ordered_lemmas : ordered_lemmas.first(max_lemmas)
  [selected_lemmas, lemma_gender, forms]
end

def pick_one(form_set)
  return nil if form_set.nil? || form_set.empty?
  form_set.to_a.sort_by { |s| [s.length, s] }.first
end

def write_anki_tsv(path, lemmas, lemma_gender, forms, gloss_map: {}, category_map: {})
  rows = []
  rows << ['#separator:tab']
  rows << ['#html:true']
  rows << ['#notetype column:1']
  rows << ['#tags column:4']

  cases = %w[gen dat acc instr loc]
  nums = %w[sing pl]

  lemmas.each do |lemma|
    gender = lemma_gender[lemma]
    gender_tag = gender.to_s
    gloss = gloss_map[lemma]
    front = gloss && !gloss.empty? ? "#{lemma} (#{gloss})" : lemma
    cat = category_map[lemma] || 'c8'

    cases.each do |k|
      nums.each do |n|
        form = pick_one(forms[[lemma, k, n]])
        next if form.nil? || form.strip.empty?
        tags = [k]
        tags << gender_tag unless gender_tag.empty?
        tags += ['noun', n, cat]
        rows << [NOTE_FRONT_TAG, front, form, tags.join(' ')]
      end
    end
  end

  CSV.open(path, 'w', col_sep: "\t", row_sep: "\n") do |csv|
    rows.each { |r| csv << r }
  end
end

if __FILE__ == $0
  out_path = ARGV[0] || File.expand_path(File.join(Dir.pwd, 'anki_polish_nouns.tsv'))
  limit_arg = ARGV[1]
  # Flags for Google Translate glossing
  enable_gt_gloss = ARGV.include?('--gt-glosses')
  gt_limit = nil
  gt_delay = 0.15
  gt_log_path = nil
  ARGV.each do |a|
    if a.start_with?('--gt-limit=')
      v = a.split('=', 2)[1]
      if v && v.downcase == 'all'
        gt_limit = nil
      else
        n = v.to_i
        gt_limit = n if n > 0
      end
    elsif a.start_with?('--gt-delay=')
      v = a.split('=', 2)[1]
      d = v.to_f
      gt_delay = d if d > 0
    elsif a.start_with?('--gt-log=')
      gt_log_path = a.split('=', 2)[1]
    end
  end
  # Default: no limit
  max_lemmas = nil
  if limit_arg
    if limit_arg.to_s.downcase == 'all'
      max_lemmas = nil
    else
      parsed = limit_arg.to_i
      max_lemmas = parsed if parsed > 0
    end
  end

  $stderr.puts "Downloading UniMorph (PL)..."
  tsv = fetch_unimorph_polish
  $stderr.puts "Parsing..."
  entries = parse_unimorph(tsv)
  $stderr.puts "Collecting nouns (limit=#{max_lemmas || 'all'})..."
  lemmas, lemma_gender, forms = collect_noun_forms(entries, max_lemmas: max_lemmas)
  $stderr.puts "Selected lemmas: #{lemmas.size}"
  # Frequency categorization
  freq_cache = File.expand_path(File.join(Dir.pwd, '.pl_freq_cache.txt'))
  $stderr.puts "Loading frequency list (cache: #{freq_cache})..."
  freq_text = fetch_frequency_list(freq_cache)
  freq_index = build_frequency_index(freq_text)
  # Second source (1000 common words)
  freq2_cache = File.expand_path(File.join(Dir.pwd, '.pl_freq2_cache.txt'))
  $stderr.puts "Loading 1000-common-words list (cache: #{freq2_cache})..."
  freq2_text = fetch_frequency_list2(freq2_cache)
  freq2_set = build_frequency2_set(freq2_text)
  category_map = {}
  cat_counts = Hash.new(0)
  lemmas.each do |lemma|
    rank = freq_index[lemma.to_s.downcase]
    # If lemma appears in either frequency source, it's c1
    if freq2_set.include?(lemma.to_s.downcase)
      cat = 'c1'
    else
      cat = category_for_rank(rank)
    end
    category_map[lemma] = cat
    cat_counts[cat] += 1
  end

  gloss_map = {}
  if enable_gt_gloss
    $stderr.puts "Fetching Google Translate glosses (limit=#{gt_limit || 'all'}, delay=#{gt_delay}s)..."
    cache_path = File.expand_path(File.join(Dir.pwd, '.gt_gloss_cache.json'))
    targets = lemmas
    targets = targets.first(gt_limit) if gt_limit
    gloss_map = build_gt_gloss_map(targets, limit: nil, delay: gt_delay, cache_path: cache_path)
    $stderr.puts "Got glosses for #{gloss_map.compact.length} / #{targets.length} lemmas"
    if gt_log_path
      File.open(gt_log_path, 'w') { |f| f.write(JSON.pretty_generate(GT_ERRORS)) }
      $stderr.puts "Wrote Google Translate error log to #{gt_log_path} (#{GT_ERRORS.length} entries)"
    elsif GT_ERRORS.any?
      $stderr.puts "GT warnings: #{GT_ERRORS.length} issues (use --gt-log=errors.json to save details)"
    end
  end
  write_anki_tsv(out_path, lemmas, lemma_gender, forms, gloss_map: gloss_map, category_map: category_map)
  # Print category counts summary
  %w[c1 c2].each do |c|
    $stderr.puts "#{c}: #{cat_counts[c]}"
  end
  $stderr.puts "Wrote #{out_path}"
end
