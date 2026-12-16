require "testml/bridge"

class TestMLBridge < TestML::Bridge
  def add(left, right)
    left + right
  end

  def cat(*values)
    values.join
  end

  def get_env(key)
    ENV[key]
  end

  def hash_lookup(hash, key)
    value = hash[key]
    value.nil? ? TestML::NULL : value
  end

  def mine
    Object.new
  end

  def sub(left, right)
    left - right
  end
end
