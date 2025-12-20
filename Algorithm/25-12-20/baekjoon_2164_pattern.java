import java.io.BufferedReader;
import java.io.IOException;
import java.io.InputStreamReader;

public class baekjoon_2164_pattern {
    public static void main(String[] args) throws NumberFormatException, IOException {
        BufferedReader br = new BufferedReader(new InputStreamReader(System.in));

        int N = Integer.parseInt(br.readLine()), k = 1;
        
        while (k < N) {
            k <<= 1;
        }
        System.out.println(k - (k - N) * 2);
    }
}

