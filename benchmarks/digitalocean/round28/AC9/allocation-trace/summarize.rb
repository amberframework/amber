# usage: summarize.rb trace-r27.txt trace-head.txt P1
def parse(path, cell)
  recs = []; on = false; cur = nil
  File.foreach(path) do |line|
    if line.start_with?("TRACE ")
      on = line.split[1] == cell; next
    end
    on = false if line.start_with?("TOTAL")
    next unless on
    if line =~ /^  (\w+) (\d+)$/
      cur = {size: $2.to_i, frames: []}; recs << cur
    elsif cur && line =~ /in '(.*)'/
      cur[:frames] << $1
    end
  end
  recs
end
def key(r)
  fr = r[:frames].reject { |f| f.start_with?("__crystal_malloc") }
  alloc = fr[0].to_s.sub(/<.*/, "")
  app = fr.find { |f| f =~ /Amber|HTTP::Request#(query_params|param_budget|params|raw_query)/ }.to_s.sub(/<.*/, "")
  "#{alloc}  <=  #{app}"
end
a = parse(ARGV[0], ARGV[2]).group_by { |r| key(r) }
b = parse(ARGV[1], ARGV[2]).group_by { |r| key(r) }
rows = (a.keys | b.keys).map do |k|
  ab = (a[k] || []).sum { |r| r[:size] }; bb = (b[k] || []).sum { |r| r[:size] }
  [bb - ab, (a[k]||[]).size, ab, (b[k]||[]).size, bb, k]
end
rows.reject { |r| r[0] == 0 && r[1] == r[3] }.sort_by { |r| -r[0].abs }.each do |d, ac, ab, bc, bb, k|
  printf "%+6d  r27 %2d/%5d  head %2d/%5d  %s\n", d, ac, ab, bc, bb, k
end
puts "net #{rows.sum { |r| r[0] }}"
